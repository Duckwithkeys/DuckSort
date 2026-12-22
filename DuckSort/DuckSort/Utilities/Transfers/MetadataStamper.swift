import Darwin
import Foundation

struct StampingError: LocalizedError {
    let file: URL
    let reason: String

    var errorDescription: String? {
        "Could not embed metadata in \(file.lastPathComponent). \(reason)"
    }
}

/// A serial worker owns a single ExifTool session for one routed copy batch.
/// Keep blocking pipe I/O off Swift's cooperative executor.
actor MetadataStamper {
    private let queue = DispatchSerialQueue(label: "DuckSort.MetadataStamper")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let executable: URL
    private let resources: URL
    private var session: Session?

    init(root: URL?) {
        #if SWIFT_PACKAGE
        let location = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/StampRuntime")
        #else
        let location = Bundle.main.bundleURL.appendingPathComponent("Contents")
        #endif
        let contents = root ?? location
        executable = contents.appendingPathComponent("Helpers/miniperl")
        resources = contents.appendingPathComponent("Resources/Stamping")
    }

    func export(_ file: PlannedFile, payload: SidecarPayload) throws -> [String] {
        try Task.checkCancellation()
        let fm = FileManager.default
        let folder = file.destination.deletingLastPathComponent()
        let staging = folder.appendingPathComponent(".ducksort-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let output = staging.appendingPathComponent("export").appendingPathExtension(file.destination.pathExtension)
        let packet = XMPTaggingService.exportSidecarURL(for: output)
        try XMPTaggingService().writeExportSidecar(payload, besideDestinationFile: output,
                                                  mergingSourceSidecar: file.sourceSidecar, exclusive: true)
        guard let document = XMPDocument(try String(contentsOf: packet, encoding: .utf8)) else {
            throw SidecarError.notXMP(packet)
        }

        let fields = Self.fields(in: document)
        var warnings: [String] = []
        if fields.isEmpty {
            try fm.copyItem(at: file.source, to: output)
        } else {
            let worker = try session ?? Session(executable: executable, resources: resources, file: file.source)
            session = worker
            warnings = try worker.write(fields: fields, packet: packet, source: file.source, output: output)
        }
        try Task.checkCancellation()
        // Publish only completed files, without overwriting a concurrent export.
        try fm.moveItem(at: output, to: file.destination)
        if file.writesSidecar {
            let target = file.usesFullFilename ? file.destination.appendingPathExtension("xmp")
                : XMPTaggingService.exportSidecarURL(for: file.destination)
            try fm.moveItem(at: packet, to: target)
        }
        return warnings
    }

    /// Absent properties leave embedded values alone. An explicitly empty
    /// property in the overlay removes the corresponding embedded value.
    static func fields(in document: XMPDocument) -> [String] {
        let properties: [(String, String, String?)] = [
            ("xmp:Rating", "-XMP:Rating", nil),
            ("xmpDM:pick", "-XMP:Pick", nil),
            ("dc:subject", "-XMP:Subject", "rdf:Bag"),
            ("lr:hierarchicalSubject", "-XMP-lr:HierarchicalSubject", "rdf:Bag"),
            ("dc:description", "-XMP:Description", "rdf:Alt"),
            ("dc:creator", "-XMP:Creator", "rdf:Seq"),
            ("dc:rights", "-XMP:Rights", "rdf:Alt"),
            ("xmpRights:UsageTerms", "-XMP:UsageTerms", "rdf:Alt"),
            ("Iptc4xmpCore:CiEmailWork", "-XMP-iptcCore:CreatorWorkEmail", nil),
            ("Iptc4xmpCore:CiTelWork", "-XMP-iptcCore:CreatorWorkTelephone", nil),
            ("Iptc4xmpCore:CiUrlWork", "-XMP-iptcCore:CreatorWorkURL", nil),
            ("photoshop:Credit", "-XMP-photoshop:Credit", nil),
            ("photoshop:City", "-XMP-photoshop:City", nil),
            ("photoshop:State", "-XMP-photoshop:State", nil),
            ("photoshop:Country", "-XMP-photoshop:Country", nil),
        ]
        var copy: [String] = []
        var clear: [String] = []
        for (name, flag, container) in properties {
            let attributes = document.descriptions.compactMap { $0.attributes[name] }
            let elements = document.elements(name)
            guard !attributes.isEmpty || !elements.isEmpty else { continue }
            // An unfamiliar representation may still be readable by ExifTool.
            // Only a structurally empty property authorizes a deletion.
            let empty = attributes.allSatisfy { $0.value.isEmpty } && elements.allSatisfy { element in
                guard element.attributes.isEmpty, element.value.isEmpty else { return false }
                if element.children.isEmpty { return true }
                guard element.children.count == 1, let child = element.children.first else { return false }
                return child.name == container && child.children.isEmpty &&
                    child.attributes.isEmpty && child.value.isEmpty
            }
            if empty { clear.append(flag + "=") }
            else { copy.append(flag) }
        }
        return clear + copy
    }

    private final class Session {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        var number = 0

        init(executable: URL, resources: URL, file: URL) throws {
            let tool = resources.appendingPathComponent("exiftool/exiftool")
            guard FileManager.default.isExecutableFile(atPath: executable.path),
                  FileManager.default.isReadableFile(atPath: tool.path) else {
                throw StampingError(file: file, reason: "The bundled ExifTool runtime is missing.")
            }
            process.executableURL = executable
            process.environment = ["LANG": "C"]
            // Disable local buildcustomize.pl, user configuration and external Perl modules.
            process.arguments = ["-f", "-e", "BEGIN { @INC = (shift) } $0 = shift; do $0; die $@ if $@",
                                 resources.appendingPathComponent("lib").path, tool.path,
                                 "-config", "", "-stay_open", "True", "-@", "-"]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = output
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
        }

        deinit {
            try? input.fileHandleForWriting.write(contentsOf: Data("-stay_open\nFalse\n".utf8))
            try? input.fileHandleForWriting.close()
        }

        func write(fields: [String], packet: URL, source: URL, output target: URL) throws -> [String] {
            number += 1
            var args = fields.filter { $0.hasSuffix("=") }
            let copies = fields.filter { !$0.hasSuffix("=") }
            if !copies.isEmpty { args += ["-tagsFromFile", packet.path] + copies }
            args += [source.path, "-o", target.path, "-echo3", "status=${status}", "-execute\(number)"]
            guard !args.contains(where: { $0.contains(where: \.isNewline) }) else {
                throw StampingError(file: source, reason: "A path contains a line break.")
            }
            try input.fileHandleForWriting.write(contentsOf: Data((args.joined(separator: "\n") + "\n").utf8))
            let response = try readResponse(for: source)
            let warnings = response.filter { $0.hasPrefix("Warning:") }
            let report = response.filter { !$0.hasPrefix("Warning:") }
            guard report == ["1 image files created", "status=0"] else {
                throw StampingError(file: source, reason: response.joined(separator: "\n"))
            }
            return warnings
        }

        private func readResponse(for file: URL) throws -> [String] {
            let handle = output.fileHandleForReading
            var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let deadline = ContinuousClock.now + .seconds(120)
            let marker = Data("{ready\(number)}\n".utf8)
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            do {
                while !bytes.suffix(marker.count).elementsEqual(marker) {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline, bytes.count < 65536 else {
                        throw StampingError(file: file, reason: "ExifTool exceeded the response limit.")
                    }
                    let ready = poll(&descriptor, 1, 100)
                    if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                    // Foundation's length-based read can wait for the entire buffer
                    // on a pipe. ExifTool leaves the pipe open between requests.
                    let count = ready > 0 ? Darwin.read(descriptor.fd, &buffer, buffer.count) : -1
                    guard count > 0 else {
                        throw StampingError(file: file, reason: "ExifTool stopped before completing the copy.")
                    }
                    bytes.append(contentsOf: buffer.prefix(count))
                }
            } catch {
                if process.isRunning { process.terminate() }
                throw error
            }
            return String(decoding: bytes.dropLast(marker.count), as: UTF8.self)
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }
}
