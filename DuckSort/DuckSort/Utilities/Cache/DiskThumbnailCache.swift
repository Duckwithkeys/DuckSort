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

    /// Pure in-memory lookup: NEVER calls `stat()` so it is safe on the MainActor.
    static func peek(for url: URL) -> ThumbnailSource? {
        sourceCache.object(forKey: url.path as NSString)?.source
    }

    static func record(_ source: ThumbnailSource) {
        sourceCache.setObject(Box(source), forKey: source.url.path as NSString)
    }

    static func cached(for url: URL) -> ThumbnailSource? {
        let key = url.path as NSString
        if let box = sourceCache.object(forKey: key) {
            return box.source
        }
        guard let fresh = ThumbnailSource(url) else { return nil }
        sourceCache.setObject(Box(fresh), forKey: key)
        return fresh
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

actor DiskThumbnailCache {

    // MARK: - Singleton

    static let shared = DiskThumbnailCache()

    // MARK: - Configuration

    /// Maximum total disk space consumed by the cache (default 500 MB).
    nonisolated let maxDiskBytes: Int = 500 * 1024 * 1024

    // MARK: - State

    private let cacheDirectory: URL
    nonisolated(unsafe) private let hashCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4000
        return cache
    }()
    private var currentDiskBytes: Int = 0
    private var pendingBytesDelta: Int = 0
    private var didScanOnLaunch = false
    private var isScanningDisk = false
    private var isEvicting = false
    nonisolated private static let ioQueue = DispatchQueue(label: "com.ducksort.diskcache.io", qos: .utility)

    // MARK: - Init

    init(directory: URL? = nil) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDirectory = directory ?? caches.appendingPathComponent("com.ducksort/thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory,
                                                 withIntermediateDirectories: true)
    }

    // MARK: - Public API

    /// Reads and pre-decompresses a cached thumbnail directly from disk off the
    /// main thread (no actor serialization, no lazy main-thread JPEG decompression).
    nonisolated func image(for source: ThumbnailSource, size: CGSize) -> NSImage? {
        let fileURL = cacheFileURL(for: source, size: size)
        guard let jpeg = CGImageSourceCreateWithURL(fileURL as CFURL, [
            kCGImageSourceTypeIdentifierHint: "public.jpeg" as CFString,
            kCGImageSourceShouldCache: false
        ] as CFDictionary),
              let rawCGImage = CGImageSourceCreateImageAtIndex(jpeg, 0, [
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            return nil
        }
        let cgImage = GPUNativeImage.normalize(rawCGImage)
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    /// Writes an NSImage to disk as JPEG. CPU JPEG encoding and atomic disk
    /// writes execute off-actor so concurrent scroll prefetches scale across
    /// all cores instead of serializing behind the actor mailbox; only byte
    /// accounting and LRU eviction touch actor-isolated state.
    nonisolated func insert(_ image: NSImage, for source: ThumbnailSource, size: CGSize) async {
        let fileURL = cacheFileURL(for: source, size: size)
        guard let jpeg = jpegData(from: image) else { return }
        let byteCount = jpeg.count
        let existingSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
        do {
            try jpeg.write(to: fileURL, options: .atomic)
            AppLogger.thumbnails.trace("Disk cache write: \(fileURL.lastPathComponent) (\(byteCount / 1024) KB)")
            await recordDiskWrite(byteCount: byteCount, existingSize: existingSize)
        } catch {
            AppLogger.thumbnails.warning("Disk cache write failed for \(fileURL.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private func recordDiskWrite(byteCount: Int, existingSize: Int) async {
        let delta = byteCount - existingSize
        if !didScanOnLaunch {
            pendingBytesDelta += delta
            await scanDiskIfNeeded()
        } else {
            currentDiskBytes = max(0, currentDiskBytes + delta)
        }
        if currentDiskBytes > maxDiskBytes {
            await evictLRU()
        }
    }

    /// Removes all cached files from disk and resets the byte counter off the actor executor.
    func evictAll() async {
        let dir = cacheDirectory
        let removedCount: Int = await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                let fm = FileManager.default
                guard let contents = try? fm.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: nil
                ) else {
                    continuation.resume(returning: 0)
                    return
                }
                for file in contents {
                    try? fm.removeItem(at: file)
                }
                continuation.resume(returning: contents.count)
            }
        }
        currentDiskBytes = 0
        pendingBytesDelta = 0
        didScanOnLaunch = true
        AppLogger.thumbnails.info("Disk cache cleared (\(removedCount) files removed)")
    }

    /// Removes the cached entry for a specific URL + size, if present.
    func remove(for source: ThumbnailSource, size: CGSize) {
        let fileURL = cacheFileURL(for: source, size: size)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? Int {
            currentDiskBytes = max(0, currentDiskBytes - size)
        }
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - Private helpers

    /// Derives a stable filename from the source version + requested size
    /// using SHA-256 so the name is always safe for the filesystem.
    nonisolated private func cacheFileURL(for source: ThumbnailSource, size: CGSize) -> URL {
        let key = source.key(size: size)
        let nsKey = key as NSString
        if let cachedHash = hashCache.object(forKey: nsKey) as String? {
            return cacheDirectory.appendingPathComponent("\(cachedHash).jpg")
        }
        let hash = SHA256.hash(data: Data(key.utf8))
            .compactMap { String(format: "%02x", $0) }
            .joined()
        hashCache.setObject(hash as NSString, forKey: nsKey)
        return cacheDirectory.appendingPathComponent("\(hash).jpg")
    }

    /// Encode an NSImage to JPEG at quality 0.85 directly via ImageIO (avoiding TIFF round-trip).
    nonisolated private func jpegData(from image: NSImage) -> Data? {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let data = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                "public.jpeg" as CFString,
                1,
                nil
            ) {
                let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
                CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
                if CGImageDestinationFinalize(destination) {
                    return data as Data
                }
            }
        }
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else { return nil }
        return bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.85]
        )
    }

    /// Scan the cache directory once on first access off the actor executor to seed `currentDiskBytes`.
    private func scanDiskIfNeeded() async {
        guard !didScanOnLaunch, !isScanningDisk else { return }
        isScanningDisk = true
        let dir = cacheDirectory
        let (fileCount, total): (Int, Int) = await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                let fm = FileManager.default
                guard let contents = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.fileSizeKey]
                ) else {
                    continuation.resume(returning: (0, 0))
                    return
                }
                var sum = 0
                for file in contents {
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    sum += size
                }
                continuation.resume(returning: (contents.count, sum))
            }
        }
        isScanningDisk = false
        guard !didScanOnLaunch else { return }
        didScanOnLaunch = true
        currentDiskBytes = max(0, total + pendingBytesDelta)
        pendingBytesDelta = 0
        AppLogger.thumbnails.info("Disk cache: \(fileCount) files, \(total / (1024 * 1024)) MB on launch")
    }

    /// Evict the oldest (by modification date) cache files off the actor executor
    /// until we are within 80% of the budget, leaving headroom before the next eviction.
    private func evictLRU() async {
        guard !isEvicting else { return }
        isEvicting = true
        let dir = cacheDirectory
        let startingBytes = currentDiskBytes
        let target = Int(Double(maxDiskBytes) * 0.80)
        let (evicted, bytesFreed): (Int, Int) = await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                let fm = FileManager.default
                let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
                guard let contents = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: keys
                ) else {
                    continuation.resume(returning: (0, 0))
                    return
                }

                let sorted = contents.compactMap { url -> (URL, Date, Int)? in
                    guard let attrs = try? url.resourceValues(forKeys: Set(keys)),
                          let date = attrs.contentModificationDate,
                          let size = attrs.fileSize else { return nil }
                    return (url, date, size)
                }.sorted { $0.1 < $1.1 }

                var simulatedBytes = startingBytes
                var evictedCount = 0
                var freed = 0
                for (url, _, size) in sorted {
                    guard simulatedBytes > target else { break }
                    try? fm.removeItem(at: url)
                    simulatedBytes = max(0, simulatedBytes - size)
                    freed += size
                    evictedCount += 1
                }
                continuation.resume(returning: (evictedCount, freed))
            }
        }
        isEvicting = false
        currentDiskBytes = max(0, currentDiskBytes - bytesFreed)
        if evicted > 0 {
            let mb = self.currentDiskBytes / (1024 * 1024)
            AppLogger.thumbnails.info("Disk cache LRU eviction: removed \(evicted) files, now \(mb) MB")
        }
    }
}
