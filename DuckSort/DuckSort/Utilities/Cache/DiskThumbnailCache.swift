//
//  DiskThumbnailCache.swift
//  DuckSort
//
//  Disk-layer of the two-tier thumbnail cache.
//
//  Architecture
//  ────────────
//  • DiskThumbnailCache  — Thread-safe actor. Stores decoded NSImage data as
//                          JPEG on disk under ~/Library/Caches/com.ducksort/thumbnails/.
//                          Keyed by SHA-256 of source version and dimensions. Tracks total
//                          disk usage and evicts LRU entries when budget exceeded.
//
//  Performance notes
//  ─────────────────
//  • JPEG re-encoding at quality 0.85 gives ~4:1 compression vs PNG with
//    imperceptible quality loss at thumbnail sizes (≤ 1200px).
//  • File writes use a background serial queue to avoid blocking callers.
//  • Metadata (modification time used as LRU proxy) is read via
//    `attributesOfItem` which is a single stat() syscall.
//  • evict() scans the cache directory only when the budget is exceeded,
//    not on every write.
//

import AppKit
import ImageIO
import CryptoKit
import Foundation
import SQLite3

/// Capture before decoding so delayed writes stay associated with the file that was read.
struct ThumbnailSource: Sendable, Equatable {
    let url: URL
    private let version: String

    private final class Box: @unchecked Sendable {
        let source: ThumbnailSource
        init(_ source: ThumbnailSource) { self.source = source }
    }

    nonisolated(unsafe) private static let sourceCache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 25_000
        return cache
    }()

    init?(_ url: URL) {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return stat(path, &info) == 0
        }) else { return nil }
        self.url = url
        let modified = info.st_mtimespec
        let changed = info.st_ctimespec
        version = "\(info.st_dev):\(info.st_ino):\(info.st_size):"
            + "\(modified.tv_sec):\(modified.tv_nsec):\(changed.tv_sec):\(changed.tv_nsec)"
    }

    /// Returns a cached `ThumbnailSource` for `url`, avoiding repeated `stat()` syscalls
    /// during scrolling across Grid, Filmstrip, and Large View.
    static func cached(for url: URL) -> ThumbnailSource? {
        let key = url.path as NSString
        if let box = sourceCache.object(forKey: key) {
            return box.source
        }
        guard let fresh = ThumbnailSource(url) else { return nil }
        sourceCache.setObject(Box(fresh), forKey: key)
        return fresh
    }

    static func prewarm(urls: [URL]) {
        for url in urls {
            _ = cached(for: url)
        }
    }

    static func invalidate(url: URL) {
        sourceCache.removeObject(forKey: url.path as NSString)
    }

    static func invalidateAll() {
        sourceCache.removeAllObjects()
    }

    func key(size: CGSize) -> String {
        "\(url.path)_\(version)_\(Int(size.width))x\(Int(size.height))"
    }
}

private let SQLITE_TRANSIENT_THUMB = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

actor DiskThumbnailCache {

    // MARK: - Singleton

    static let shared = DiskThumbnailCache()

    // MARK: - Configuration

    /// Maximum total disk space consumed by the pack database (default 500 MB).
    nonisolated let maxDiskBytes: Int = 500 * 1024 * 1024

    // MARK: - State

    private let cacheDirectory: URL
    private let databaseURL: URL
    nonisolated(unsafe) private var db: OpaquePointer?
    nonisolated private let dbLock = NSLock()
    private var currentDiskBytes: Int = 0
    private var didSeedBytes = false

    // MARK: - Init

    init(directory: URL? = nil) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDirectory = directory ?? caches.appendingPathComponent("com.ducksort/thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        databaseURL = cacheDirectory.appendingPathComponent("thumbnails_pack_v1.sqlite")
        openDatabase()
    }

    deinit {
        dbLock.lock()
        if let db { sqlite3_close(db) }
        db = nil
        dbLock.unlock()
    }

    nonisolated private func openDatabase() {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        sqlite3_exec(handle, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA temp_store=MEMORY;", nil, nil, nil)
        // Enable 256 MB memory-mapped reads straight from the OS page cache.
        sqlite3_exec(handle, "PRAGMA mmap_size=268435456;", nil, nil, nil)
        let createSQL = """
        CREATE TABLE IF NOT EXISTS thumbnails (
            key TEXT PRIMARY KEY,
            data BLOB NOT NULL,
            byte_size INTEGER NOT NULL,
            last_access REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_thumbnails_last_access ON thumbnails (last_access);
        """
        sqlite3_exec(handle, createSQL, nil, nil, nil)
        dbLock.lock()
        self.db = handle
        dbLock.unlock()
    }

    // MARK: - Public API

    /// Reads and pre-decompresses a cached thumbnail directly from the memory-mapped
    /// SQLite pack cache as a `CGImage` (zero per-file `open`/`stat`/`close` syscalls).
    nonisolated func cgImage(for source: ThumbnailSource, size: CGSize) -> CGImage? {
        guard let data = readBlob(forKey: source.key(size: size)) else { return nil }
        guard let jpeg = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceTypeIdentifierHint: "public.jpeg" as CFString,
            kCGImageSourceShouldCache: false
        ] as CFDictionary),
              let cgImage = CGImageSourceCreateImageAtIndex(jpeg, 0, [
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            return nil
        }
        return cgImage
    }

    /// Reads and pre-decompresses a cached thumbnail directly from the pack cache.
    nonisolated func image(for source: ThumbnailSource, size: CGSize) -> NSImage? {
        guard let cg = cgImage(for: source, size: size) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Writes a thumbnail JPEG blob into the pack cache.
    func insert(_ image: NSImage, for source: ThumbnailSource, size: CGSize) {
        guard let jpeg = jpegData(from: image) else { return }
        insertJPEGData(jpeg, for: source, size: size)
    }

    func insertCGImage(_ cgImage: CGImage, for source: ThumbnailSource, size: CGSize) {
        guard let jpeg = jpegData(from: cgImage) else { return }
        insertJPEGData(jpeg, for: source, size: size)
    }

    private func insertJPEGData(_ jpeg: Data, for source: ThumbnailSource, size: CGSize) {
        seedBytesIfNeeded()
        let key = source.key(size: size)
        let byteCount = jpeg.count
        let now = Date().timeIntervalSinceReferenceDate
        let sql = """
        INSERT INTO thumbnails (key, data, byte_size, last_access)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET
            data = excluded.data,
            byte_size = excluded.byte_size,
            last_access = excluded.last_access;
        """
        var previousBytes = 0
        dbLock.lock()
        guard let db else {
            dbLock.unlock()
            return
        }
        var sizeStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT byte_size FROM thumbnails WHERE key = ?;", -1, &sizeStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(sizeStmt, 1, key, -1, SQLITE_TRANSIENT_THUMB)
            if sqlite3_step(sizeStmt) == SQLITE_ROW {
                previousBytes = Int(sqlite3_column_int64(sizeStmt, 0))
            }
            sqlite3_finalize(sizeStmt)
        }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT_THUMB)
            _ = jpeg.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(raw.count), SQLITE_TRANSIENT_THUMB)
            }
            sqlite3_bind_int64(stmt, 3, Int64(byteCount))
            sqlite3_bind_double(stmt, 4, now)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
        dbLock.unlock()

        currentDiskBytes = max(0, currentDiskBytes - previousBytes) + byteCount
        if currentDiskBytes > maxDiskBytes {
            evictLRU()
        }
    }

    /// Removes all cached entries from the pack cache.
    func evictAll() {
        dbLock.lock()
        if let db {
            sqlite3_exec(db, "DELETE FROM thumbnails;", nil, nil, nil)
            sqlite3_exec(db, "VACUUM;", nil, nil, nil)
        }
        dbLock.unlock()
        currentDiskBytes = 0
        AppLogger.thumbnails.info("Disk thumbnail pack cache cleared")
    }

    /// Removes a specific cached entry.
    func remove(for source: ThumbnailSource, size: CGSize) {
        let key = source.key(size: size)
        var removedBytes = 0
        dbLock.lock()
        if let db {
            var sizeStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT byte_size FROM thumbnails WHERE key = ?;", -1, &sizeStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(sizeStmt, 1, key, -1, SQLITE_TRANSIENT_THUMB)
                if sqlite3_step(sizeStmt) == SQLITE_ROW {
                    removedBytes = Int(sqlite3_column_int64(sizeStmt, 0))
                }
                sqlite3_finalize(sizeStmt)
            }
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM thumbnails WHERE key = ?;", -1, &delStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(delStmt, 1, key, -1, SQLITE_TRANSIENT_THUMB)
                sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }
        }
        dbLock.unlock()
        currentDiskBytes = max(0, currentDiskBytes - removedBytes)
    }

    // MARK: - Private helpers

    nonisolated private func readBlob(forKey key: String) -> Data? {
        dbLock.lock()
        defer { dbLock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM thumbnails WHERE key = ?;", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT_THUMB)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(stmt, 0) else {
            return nil
        }
        let length = Int(sqlite3_column_bytes(stmt, 0))
        guard length > 0 else { return nil }
        return Data(bytes: bytes, count: length)
    }

    nonisolated private func jpegData(from cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            "public.jpeg" as CFString,
            1,
            nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        return CGImageDestinationFinalize(destination) ? (data as Data) : nil
    }

    /// Encode an NSImage to JPEG at quality 0.85 directly via ImageIO.
    nonisolated private func jpegData(from image: NSImage) -> Data? {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return jpegData(from: cgImage)
        }
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    private func seedBytesIfNeeded() {
        guard !didSeedBytes else { return }
        didSeedBytes = true
        var total = 0
        dbLock.lock()
        if let db {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(byte_size), 0) FROM thumbnails;", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW {
                    total = Int(sqlite3_column_int64(stmt, 0))
                }
                sqlite3_finalize(stmt)
            }
        }
        dbLock.unlock()
        currentDiskBytes = total
        AppLogger.thumbnails.info("Disk thumbnail pack cache: \(total / (1024 * 1024)) MB on launch")
    }

    private func evictLRU() {
        let target = Int(Double(maxDiskBytes) * 0.80)
        guard currentDiskBytes > target else { return }
        var bytesToRemove = currentDiskBytes - target
        var deletedKeys: [String] = []
        var removedBytes = 0

        dbLock.lock()
        guard let db else {
            dbLock.unlock()
            return
        }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT key, byte_size FROM thumbnails ORDER BY last_access ASC;", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW && bytesToRemove > 0 {
                if let cStr = sqlite3_column_text(stmt, 0) {
                    deletedKeys.append(String(cString: cStr))
                    let sz = Int(sqlite3_column_int64(stmt, 1))
                    bytesToRemove -= sz
                    removedBytes += sz
                }
            }
            sqlite3_finalize(stmt)
        }
        if !deletedKeys.isEmpty {
            sqlite3_exec(db, "BEGIN TRANSACTION;", nil, nil, nil)
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM thumbnails WHERE key = ?;", -1, &delStmt, nil) == SQLITE_OK {
                for key in deletedKeys {
                    sqlite3_reset(delStmt)
                    sqlite3_bind_text(delStmt, 1, key, -1, SQLITE_TRANSIENT_THUMB)
                    sqlite3_step(delStmt)
                }
                sqlite3_finalize(delStmt)
            }
            sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        }
        dbLock.unlock()
        currentDiskBytes = max(0, currentDiskBytes - removedBytes)
        if !deletedKeys.isEmpty {
            AppLogger.thumbnails.info("Disk thumbnail pack LRU eviction: removed \(deletedKeys.count) entries, now \(self.currentDiskBytes / (1024 * 1024)) MB")
        }
    }
}
