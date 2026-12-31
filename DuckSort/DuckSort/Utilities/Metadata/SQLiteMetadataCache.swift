//
//  SQLiteMetadataCache.swift
//  DuckSort
//
//  Persistent SQLite WAL-mode cache for EXIF metadata + XMP sidecar data.
//  Keyed by standardized file path with automatic invalidation whenever the
//  media file's (mtime, size) or sidecar `.xmp` mtime changes on disk.
//
//  Makes reopening a 5,000+ photo folder load all EXIF, flags, star ratings,
//  tags, and captions in ~15–30 ms instead of re-parsing thousands of files.
//

import Darwin
import Foundation
import SQLite3

struct CachedPhotoMetadataEntry: Codable, Sendable {
    let metadata: MetadataSnapshot
    let sidecarTags: [String]
    let sidecarRating: Int?
    let sidecarPick: Int?
    let sidecarDescription: String?
}

final class SQLiteMetadataCache: @unchecked Sendable {
    static let shared = SQLiteMetadataCache()

    private let lock = NSLock()
    private var db: OpaquePointer?

    init(databaseURL: URL? = nil) {
        let url: URL
        if let databaseURL {
            url = databaseURL
        } else {
            let caches = FileManager.default
                .urls(for: .cachesDirectory, in: .userDomainMask)
                .first ?? FileManager.default.temporaryDirectory
            let dir = caches.appendingPathComponent("com.ducksort", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            url = dir.appendingPathComponent("metadata_v1.sqlite")
        }
        openDatabase(at: url)
    }

    deinit {
        lock.lock()
        if let db { sqlite3_close(db) }
        db = nil
        lock.unlock()
    }

    private func openDatabase(at url: URL) {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        self.db = handle

        sqlite3_exec(handle, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA temp_store=MEMORY;", nil, nil, nil)

        let createSQL = """
        CREATE TABLE IF NOT EXISTS photo_metadata_cache (
            path TEXT PRIMARY KEY,
            mtime REAL NOT NULL,
            file_size INTEGER NOT NULL,
            xmp_mtime REAL NOT NULL,
            payload BLOB NOT NULL
        );
        """
        sqlite3_exec(handle, createSQL, nil, nil, nil)
    }

    /// Computes lightweight file fingerprint `(mtime, fileSize, xmpMtime)` using
    /// stack-allocated POSIX `stat()` with zero Objective-C heap allocations.
    nonisolated static func fingerprint(for mediaURL: URL, xmpURL: URL?) -> (mtime: Double, fileSize: Int64, xmpMtime: Double) {
        var mediaStat = stat()
        var mtime: Double = 0
        var size: Int64 = 0
        if mediaURL.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return stat(path, &mediaStat) == 0
        }) {
            mtime = Double(mediaStat.st_mtimespec.tv_sec) + Double(mediaStat.st_mtimespec.tv_nsec) * 1e-9
            size = Int64(mediaStat.st_size)
        }

        var xmpMtime: Double = -1
        if let xmpURL {
            var xmpStat = stat()
            if xmpURL.withUnsafeFileSystemRepresentation({ path in
                guard let path else { return false }
                return stat(path, &xmpStat) == 0
            }) {
                xmpMtime = Double(xmpStat.st_mtimespec.tv_sec) + Double(xmpStat.st_mtimespec.tv_nsec) * 1e-9
            }
        }
        return (mtime, size, xmpMtime)
    }

    /// Batch lookup of cached metadata entries with lock-minimal phases:
    /// 1. Canonicalize paths and compute POSIX `stat()` fingerprints outside `lock`
    ///    (parallelized for large batches).
    /// 2. Hold `lock` only for `BEGIN DEFERRED` → prepared `SELECT` → `COMMIT`.
    /// 3. JSON-decode matching payloads outside `lock` (parallelized for large hits).
    func batchLookup(
        items: [(id: UUID, mediaURL: URL, xmpURL: URL?)]
    ) -> [UUID: CachedPhotoMetadataEntry] {
        guard !items.isEmpty else { return [:] }

        struct PreparedLookup: Sendable {
            let id: UUID
            let path: String
            let mtime: Double
            let fileSize: Int64
            let xmpMtime: Double
        }

        let count = items.count
        var prepared = [PreparedLookup?](repeating: nil, count: count)
        if count >= 64 {
            let workerCount = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
            let chunkSize = (count + workerCount - 1) / workerCount
            prepared.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                let addr = Int(bitPattern: base)
                DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
                    let start = worker * chunkSize
                    let end = min(count, start + chunkSize)
                    guard start < end else { return }
                    let ptr = UnsafeMutablePointer<PreparedLookup?>(bitPattern: addr)!
                    for i in start..<end {
                        let item = items[i]
                        let fp = Self.fingerprint(for: item.mediaURL, xmpURL: item.xmpURL)
                        ptr[i] = PreparedLookup(
                            id: item.id,
                            path: item.mediaURL.standardizedFileURL.path,
                            mtime: fp.mtime,
                            fileSize: fp.fileSize,
                            xmpMtime: fp.xmpMtime
                        )
                    }
                }
            }
        } else {
            for i in 0..<count {
                let item = items[i]
                let fp = Self.fingerprint(for: item.mediaURL, xmpURL: item.xmpURL)
                prepared[i] = PreparedLookup(
                    id: item.id,
                    path: item.mediaURL.standardizedFileURL.path,
                    mtime: fp.mtime,
                    fileSize: fp.fileSize,
                    xmpMtime: fp.xmpMtime
                )
            }
        }

        var rawHits: [(id: UUID, data: Data)] = []
        rawHits.reserveCapacity(count)

        lock.lock()
        if let db {
            sqlite3_exec(db, "BEGIN DEFERRED;", nil, nil, nil)
            let sql = "SELECT mtime, file_size, xmp_mtime, payload FROM photo_metadata_cache WHERE path = ?1;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                for maybeItem in prepared {
                    guard let item = maybeItem else { continue }
                    sqlite3_reset(stmt)
                    sqlite3_bind_text(stmt, 1, item.path, -1, transient)

                    if sqlite3_step(stmt) == SQLITE_ROW {
                        let cachedMtime = sqlite3_column_double(stmt, 0)
                        let cachedSize = sqlite3_column_int64(stmt, 1)
                        let cachedXmpMtime = sqlite3_column_double(stmt, 2)
                        if abs(cachedMtime - item.mtime) < 1e-6
                            && cachedSize == item.fileSize
                            && abs(cachedXmpMtime - item.xmpMtime) < 1e-6,
                           let blobPtr = sqlite3_column_blob(stmt, 3) {
                            let byteCount = Int(sqlite3_column_bytes(stmt, 3))
                            rawHits.append((item.id, Data(bytes: blobPtr, count: byteCount)))
                        }
                    }
                }
                sqlite3_finalize(stmt)
            }
            sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        }
        lock.unlock()

        guard !rawHits.isEmpty else { return [:] }
        let frozenHits = rawHits

        var hits: [UUID: CachedPhotoMetadataEntry] = [:]
        hits.reserveCapacity(frozenHits.count)
        if frozenHits.count >= 64 {
            let hitCount = frozenHits.count
            let workerCount = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
            let chunkSize = (hitCount + workerCount - 1) / workerCount
            var decoded = [(UUID, CachedPhotoMetadataEntry)?](repeating: nil, count: hitCount)
            decoded.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                let addr = Int(bitPattern: base)
                DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
                    let start = worker * chunkSize
                    let end = min(hitCount, start + chunkSize)
                    guard start < end else { return }
                    let localDecoder = JSONDecoder()
                    let ptr = UnsafeMutablePointer<(UUID, CachedPhotoMetadataEntry)?>(bitPattern: addr)!
                    for i in start..<end {
                        let hit = frozenHits[i]
                        if let entry = try? localDecoder.decode(CachedPhotoMetadataEntry.self, from: hit.data) {
                            ptr[i] = (hit.id, entry)
                        }
                    }
                }
            }
            for item in decoded {
                if let (id, entry) = item { hits[id] = entry }
            }
        } else {
            let localDecoder = JSONDecoder()
            for hit in rawHits {
                if let entry = try? localDecoder.decode(CachedPhotoMetadataEntry.self, from: hit.data) {
                    hits[hit.id] = entry
                }
            }
        }
        return hits
    }

    /// Stores a batch of metadata entries inside a single SQLite transaction,
    /// performing JSON encoding and POSIX `stat()` fingerprints outside `lock`.
    func batchStore(
        _ entries: [(mediaURL: URL, xmpURL: URL?, entry: CachedPhotoMetadataEntry)]
    ) {
        guard !entries.isEmpty else { return }

        struct PreparedStore: Sendable {
            let path: String
            let mtime: Double
            let fileSize: Int64
            let xmpMtime: Double
            let data: Data
        }

        let count = entries.count
        var prepared = [PreparedStore?](repeating: nil, count: count)
        if count >= 64 {
            let workerCount = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
            let chunkSize = (count + workerCount - 1) / workerCount
            prepared.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                let addr = Int(bitPattern: base)
                DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
                    let start = worker * chunkSize
                    let end = min(count, start + chunkSize)
                    guard start < end else { return }
                    let localEncoder = JSONEncoder()
                    let ptr = UnsafeMutablePointer<PreparedStore?>(bitPattern: addr)!
                    for i in start..<end {
                        let item = entries[i]
                        guard let data = try? localEncoder.encode(item.entry) else { continue }
                        let fp = Self.fingerprint(for: item.mediaURL, xmpURL: item.xmpURL)
                        ptr[i] = PreparedStore(
                            path: item.mediaURL.standardizedFileURL.path,
                            mtime: fp.mtime,
                            fileSize: fp.fileSize,
                            xmpMtime: fp.xmpMtime,
                            data: data
                        )
                    }
                }
            }
        } else {
            let localEncoder = JSONEncoder()
            for i in 0..<count {
                let item = entries[i]
                guard let data = try? localEncoder.encode(item.entry) else { continue }
                let fp = Self.fingerprint(for: item.mediaURL, xmpURL: item.xmpURL)
                prepared[i] = PreparedStore(
                    path: item.mediaURL.standardizedFileURL.path,
                    mtime: fp.mtime,
                    fileSize: fp.fileSize,
                    xmpMtime: fp.xmpMtime,
                    data: data
                )
            }
        }

        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)
        let sql = """
        INSERT OR REPLACE INTO photo_metadata_cache (path, mtime, file_size, xmp_mtime, payload)
        VALUES (?1, ?2, ?3, ?4, ?5);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        for maybeItem in prepared {
            guard let item = maybeItem else { continue }
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, item.path, -1, transient)
            sqlite3_bind_double(stmt, 2, item.mtime)
            sqlite3_bind_int64(stmt, 3, item.fileSize)
            sqlite3_bind_double(stmt, 4, item.xmpMtime)
            _ = item.data.withUnsafeBytes { rawBuf in
                sqlite3_bind_blob(stmt, 5, rawBuf.baseAddress, Int32(item.data.count), transient)
            }
            sqlite3_step(stmt)
        }

        sqlite3_exec(db, "COMMIT;", nil, nil, nil)
    }
}
