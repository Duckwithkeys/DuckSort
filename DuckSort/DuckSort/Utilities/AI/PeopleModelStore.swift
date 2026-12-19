import CoreML
import CryptoKit
import Foundation
import libzstd

actor PeopleModelStore {
    static let release = URL(string: "https://github.com/Duckwithkeys/DuckSort/releases/download/people-models-v1/")!
    static let standard = FaceModelSelection(recognizer: .auraFace)
    static let location = URL.applicationSupportDirectory.appending(path: "DuckSort/Models", directoryHint: .isDirectory)

    struct Asset: Decodable, Sendable {
        let name: String
        let id: String
        let archiveSHA256: String
        let bytes: Int64
        let tarBytes: Int64
    }

    enum Failure: LocalizedError {
        case invalid, unavailable, space
        var errorDescription: String? {
            switch self {
            case .invalid: "The model package failed verification. Try downloading it again."
            case .unavailable: "The model download is unavailable. Retry later or choose a compiled model folder."
            case .space: "Free up disk space before installing the People models."
            }
        }
    }

    static func catalog() throws -> [Asset] {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let file = bundle.url(forResource: "PeopleModels", withExtension: "json") else { throw Failure.invalid }
        let assets = try JSONDecoder().decode([Asset].self, from: Data(contentsOf: file))
        guard assets.map(\.name) == [standard.detector.rawValue, standard.recognizer.rawValue] else {
            throw Failure.invalid
        }
        return assets
    }

    // Match package_people_models.py. Fixed-width content digests and a NUL
    // delimiter make the identity independent of metadata and archive order.
    static func identity(_ folder: URL) throws -> String {
        let fm = FileManager.default
        guard try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.invalid }
        var hash = SHA256()
        func visit(_ directory: URL, prefix: String) throws {
            for name in try fm.contentsOfDirectory(atPath: directory.path).sorted() {
                let file = directory.appendingPathComponent(name)
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                guard info.isSymbolicLink != true else { throw Failure.invalid }
                if info.isDirectory == true {
                    try visit(file, prefix: prefix + name + "/")
                } else if info.isRegularFile == true {
                    if name == ".DS_Store" { continue }
                    hash.update(data: Data((prefix + name + "\0").utf8))
                    hash.update(data: Data(try digest(file)))
                } else { throw Failure.invalid }
            }
        }
        try visit(folder, prefix: "")
        return hex(hash.finalize())
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func digest(_ file: URL) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize()
    }

    static func files(in directory: URL, selection: FaceModelSelection) -> [String: URL] {
        let active = directory.appendingPathComponent("active.json")
        let ids = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: active))) ?? [:]
        var files: [String: URL] = [:]
        for name in [selection.detector.rawValue, selection.recognizer.rawValue] {
            var base = directory
            if let id = ids[name], id.utf8.count == 64, id.allSatisfy(\.isHexDigit) {
                base.appendPathComponent(id)
            }
            files[name] = base.appendingPathComponent(name + ".mlmodelc")
        }
        return files
    }

    typealias Report = @Sendable (String, Int64, Int64) -> Void
    private let root: URL
    private let fm = FileManager.default
    private var resume: (url: URL, data: Data)?

    init(root: URL = location) { self.root = root }

    func install(from source: URL = release, report: @escaping Report = { _, _, _ in }) async throws {
        let assets = try Self.catalog()
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var pending: [Asset] = []
        var active: [String: String] = [:]
        for asset in assets {
            active[asset.name] = asset.id
            let model = root.appendingPathComponent(asset.id).appendingPathComponent(asset.name + ".mlmodelc")
            if (try? Self.identity(model)) != asset.id { pending.append(asset) }
        }
        let total = pending.reduce(Int64(0)) { $0 + $1.bytes }
        var done: Int64 = 0
        for asset in pending {
            try Task.checkCancellation()
            let capacity = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let available = capacity.volumeAvailableCapacityForImportantUsage,
               available < asset.bytes + 2 * asset.tarBytes { throw Failure.space }
            let temporary = root.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: temporary) }
            let url = source.appendingPathComponent(asset.name + ".tar.zst")
            let archive = temporary.appendingPathComponent("model.tar.zst")
            report(asset.name, done, total)
            if url.isFileURL {
                try fm.copyItem(at: url, to: archive)
            } else {
                try await download(url, to: archive, size: asset.bytes) { [done] bytes in
                    report(asset.name, done + bytes, total)
                }
            }
            done += asset.bytes
            report("Verifying " + asset.name, done, total)
            let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard size == Int(asset.bytes), try Self.hex(Self.digest(archive)) == asset.archiveSHA256 else {
                throw Failure.invalid
            }
            let tar = temporary.appendingPathComponent("model.tar")
            try Self.expand(archive, into: tar, limit: asset.tarBytes)
            let staged = temporary.appendingPathComponent("verified")
            try fm.createDirectory(at: staged, withIntermediateDirectories: false)
            // Only the exact archive pinned in the app reaches the system tar reader.
            let unpack = Process()
            unpack.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            unpack.arguments = ["-xf", tar.path, "-C", staged.path]
            unpack.environment = ["COPYFILE_DISABLE": "1"]
            try unpack.run()
            unpack.waitUntilExit()
            guard unpack.terminationStatus == 0 else { throw Failure.invalid }
            let compiled = staged.appendingPathComponent(asset.name + ".mlmodelc")
            guard try Self.identity(compiled) == asset.id else { throw Failure.invalid }
            _ = try MLModel(contentsOf: compiled)
            try Task.checkCancellation()
            let destination = root.appendingPathComponent(asset.id)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: destination)
            }
        }
        // The old pair remains selected until both installed models can load.
        for asset in assets {
            let file = root.appendingPathComponent(asset.id).appendingPathComponent(asset.name + ".mlmodelc")
            _ = try MLModel(contentsOf: file)
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(active).write(to: root.appendingPathComponent("active.json"), options: .atomic)
    }

    private func download(_ url: URL, to file: URL, size: Int64, report: @escaping @Sendable (Int64) -> Void) async throws {
        let delegate = ModelDownloadProgress(limit: size, report: report)
        let saved = resume
        resume = nil
        do {
            let result: (URL, URLResponse)
            if let saved, saved.url == url {
                result = try await URLSession.shared.download(resumeFrom: saved.data, delegate: delegate)
            } else {
                result = try await URLSession.shared.download(from: url, delegate: delegate)
            }
            let (temp, response) = result
            defer { try? fm.removeItem(at: temp) }
            guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode) else {
                throw Failure.unavailable
            }
            try fm.moveItem(at: temp, to: file)
        } catch {
            if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                resume = (url, data)
            }
            throw error
        }
    }

    private static func expand(_ archive: URL, into file: URL, limit: Int64) throws {
        guard let stream = ZSTD_createDStream() else { throw Failure.invalid }
        defer { ZSTD_freeDStream(stream) }
        guard ZSTD_isError(ZSTD_initDStream(stream)) == 0 else { throw Failure.invalid }
        let input = try FileHandle(forReadingFrom: archive)
        defer { try? input.close() }
        try Data().write(to: file)
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        var buffer = Data(count: ZSTD_DStreamOutSize())
        var remaining = limit
        var finished = false
        while let chunk = try input.read(upToCount: ZSTD_DStreamInSize()), !chunk.isEmpty {
            try Task.checkCancellation()
            try chunk.withUnsafeBytes { bytes in
                var source = ZSTD_inBuffer(src: bytes.baseAddress, size: bytes.count, pos: 0)
                while source.pos < source.size {
                    guard !finished else { throw Failure.invalid }
                    let count = try buffer.withUnsafeMutableBytes { raw in
                        var target = ZSTD_outBuffer(dst: raw.baseAddress, size: raw.count, pos: 0)
                        let status = ZSTD_decompressStream(stream, &target, &source)
                        guard ZSTD_isError(status) == 0 else { throw Failure.invalid }
                        finished = status == 0
                        return target.pos
                    }
                    remaining -= Int64(count)
                    guard remaining >= 0 else { throw Failure.invalid }
                    try output.write(contentsOf: buffer.prefix(count))
                }
            }
        }
        guard finished, remaining == 0 else { throw Failure.invalid }
    }
}

private final class ModelDownloadProgress: NSObject, URLSessionDownloadDelegate {
    let limit: Int64
    let report: @Sendable (Int64) -> Void
    init(limit: Int64, report: @escaping @Sendable (Int64) -> Void) {
        self.limit = limit
        self.report = report
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit { downloadTask.cancel() }
        else if totalBytesWritten / 1_000_000 != (totalBytesWritten - bytesWritten) / 1_000_000 {
            report(totalBytesWritten)
        }
    }
}
