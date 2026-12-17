import Testing
import Foundation
import AppKit
@testable import DuckSort

// MARK: - ThumbnailCacheTests

struct ThumbnailCacheTests {

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func photo() throws -> ThumbnailSource {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(UUID()).jpg")
        try jpeg(width: 80, height: 40).write(to: url)
        return try #require(ThumbnailSource(url))
    }

    private var diskCache: DiskThumbnailCache {
        DiskThumbnailCache(directory: directory.appendingPathComponent("cache"))
    }

    private func jpeg(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }

    @Test
    func replacementAtSamePathRefreshesThumbnail() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
        try jpeg(width: 80, height: 40).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let size = CGSize(width: 200, height: 200)
        let service = ThumbnailService.shared
        let first = await service.thumbnail(for: url, size: size)
        let landscape = try #require(first)
        #expect(landscape.size.width > landscape.size.height)
        let repeatHit = await service.thumbnail(for: url, size: size)
        #expect(repeatHit === landscape)

        try jpeg(width: 40, height: 80).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path
        )
        #expect(ThumbnailCache.global.anyCachedImage(for: url) == nil)
        let second = await service.thumbnail(for: url, size: size)
        let portrait = try #require(second)
        #expect(portrait.size.width < portrait.size.height)
        try FileManager.default.removeItem(at: url)
        #expect(ThumbnailCache.global.image(for: url, size: size) == nil)
    }

    // MARK: - ThumbnailCache (memory tier)

    @Test
    func memoryCache_insertAndRetrieve() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailCache()
        let source = try photo()
        let size = CGSize(width: 300, height: 300)
        let image = NSImage(size: NSSize(width: 300, height: 300))

        #expect(cache.image(for: source, size: size) == nil)
        cache.insert(image, for: source, size: size)
        try #require(cache.image(for: source, size: size) != nil)
    }

    @Test
    func memoryCache_differentSizesAreIndependent() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailCache()
        let source = try photo()
        let smallSize = CGSize(width: 128, height: 128)
        let largeSize = CGSize(width: 600, height: 600)

        let small = NSImage(size: NSSize(width: 128, height: 128))
        let large = NSImage(size: NSSize(width: 600, height: 600))

        cache.insert(small, for: source, size: smallSize)
        cache.insert(large, for: source, size: largeSize)

        #expect(cache.image(for: source, size: smallSize)?.size.width == 128)
        #expect(cache.image(for: source, size: largeSize)?.size.width == 600)
    }

    @Test
    func memoryCache_evictAll() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailCache()
        let source = try photo()
        let size = CGSize(width: 300, height: 300)
        let image = NSImage(size: NSSize(width: 300, height: 300))

        cache.insert(image, for: source, size: size)
        try #require(cache.image(for: source, size: size) != nil)
        cache.evictAll()
        #expect(cache.image(for: source, size: size) == nil)
    }

    @Test
    func memoryCache_removeSpecificEntry() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailCache()
        let source = try photo()
        let size = CGSize(width: 300, height: 300)
        let image = NSImage(size: NSSize(width: 300, height: 300))

        cache.insert(image, for: source, size: size)
        try #require(cache.image(for: source, size: size) != nil)
        cache.remove(for: source, size: size)
        #expect(cache.image(for: source, size: size) == nil)
    }

    @Test
    func memoryCache_differentURLsSeparateEntries() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailCache()
        let size = CGSize(width: 300, height: 300)
        let sourceA = try photo()
        let sourceB = try photo()
        let imgA = NSImage(size: NSSize(width: 100, height: 100))
        let imgB = NSImage(size: NSSize(width: 200, height: 200))

        cache.insert(imgA, for: sourceA, size: size)
        cache.insert(imgB, for: sourceB, size: size)

        #expect(cache.image(for: sourceA, size: size)?.size.width == 100)
        #expect(cache.image(for: sourceB, size: size)?.size.width == 200)
        // Removing A should not affect B
        cache.remove(for: sourceA, size: size)
        #expect(cache.image(for: sourceA, size: size) == nil)
        try #require(cache.image(for: sourceB, size: size) != nil)
    }

    // MARK: - DiskThumbnailCache

    @Test
    func diskCacheRejectsReplacementWithSameSizeAndDate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
        let data = try jpeg(width: 80, height: 40)
        let image = try #require(NSImage(data: data))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let cache = diskCache
        let size = CGSize(width: 200, height: 200)
        let original = try #require(ThumbnailSource(url))
        await cache.insert(image, for: original, size: size)
        try #require(cache.image(for: original, size: size) != nil)
        try Data(repeating: 1, count: data.count).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let replacement = try #require(ThumbnailSource(url))
        #expect(cache.image(for: replacement, size: size) == nil)
    }

    @Test
    func diskCache_insertAndRetrieve() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = diskCache
        let source = try photo()
        let size = CGSize(width: 64, height: 64)

        let image = try #require(NSImage(contentsOf: source.url))

        let miss = cache.image(for: source, size: size)
        #expect(miss == nil)

        // Insert then retrieve
        await cache.insert(image, for: source, size: size)
        let hit = cache.image(for: source, size: size)
        try #require(hit != nil)
    }

    @Test
    func diskCache_evictAll_emptiesCache() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = diskCache
        let source = try photo()
        let size = CGSize(width: 32, height: 32)
        let image = try #require(NSImage(contentsOf: source.url))

        await cache.insert(image, for: source, size: size)
        try #require(cache.image(for: source, size: size) != nil)
        await cache.evictAll()

        let hit = cache.image(for: source, size: size)
        #expect(hit == nil)
    }

    @Test
    func diskCache_remove_specificEntry() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = diskCache
        let sourceA = try photo()
        let sourceB = try photo()
        let size = CGSize(width: 32, height: 32)
        let imageA = try #require(NSImage(contentsOf: sourceA.url))
        let imageB = try #require(NSImage(contentsOf: sourceB.url))

        await cache.insert(imageA, for: sourceA, size: size)
        await cache.insert(imageB, for: sourceB, size: size)

        try #require(cache.image(for: sourceA, size: size) != nil)
        // Remove only A
        await cache.remove(for: sourceA, size: size)

        let hitA = cache.image(for: sourceA, size: size)
        let hitB = cache.image(for: sourceB, size: size)
        #expect(hitA == nil)
        try #require(hitB != nil)
    }

    // MARK: - AsyncSemaphore

    @Test
    func asyncSemaphore_limitsConcurrency() async {
        let limit = 3
        let semaphore = AsyncSemaphore(limit: limit)
        let counter = LockProtected(0)
        let maxObserved = LockProtected(0)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    try? await semaphore.acquire()
                    let current = counter.modify { $0 + 1 }
                    maxObserved.modify { max($0, current) }
                    // Simulate work
                    try? await Task.sleep(nanoseconds: 1_000_000)
                    counter.modify { $0 - 1 }
                    await semaphore.release()
                }
            }
        }

        #expect(maxObserved.value <= limit)
    }
}

// MARK: - Test utilities

/// Simple thread-safe wrapper for reading/mutating a value in concurrent tests.
final class LockProtected<T>: @unchecked Sendable {
    private var _value: T
    private let lock = NSLock()
    init(_ value: T) { _value = value }
    var value: T { lock.withLock { _value } }
    @discardableResult
    func modify(_ transform: (T) -> T) -> T {
        lock.withLock {
            _value = transform(_value)
            return _value
        }
    }
}
