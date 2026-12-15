import Foundation

struct Rating: Codable, Equatable {
    let rating: Int
}

enum ProbeFailure: Error {
    case unexpectedReply
    case helperExited(Int32)
}

func testPipe() async throws {
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "Contents/Helpers/DuckSortMetadataProbe")
    helper.arguments = ["source.jpg"]
    helper.environment = ["PATH": "/nonexistent"]
    let input = Pipe()
    let output = Pipe()
    helper.standardInput = input
    helper.standardOutput = output
    try helper.run()
    defer {
        if helper.isRunning { helper.terminate() }
    }

    var replies = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
    for value in [4, 2] {
        let request = Rating(rating: value)
        var data = try JSONEncoder().encode(request)
        data.append(0x0a)
        try input.fileHandleForWriting.write(contentsOf: data)
        guard let line = try await replies.next(),
              try JSONDecoder().decode(Rating.self, from: Data(line.utf8)) == request else {
            throw ProbeFailure.unexpectedReply
        }
    }
    try input.fileHandleForWriting.close()
    helper.waitUntilExit()
    guard helper.terminationStatus == 0 else {
        throw ProbeFailure.helperExited(helper.terminationStatus)
    }
    print("Two embedded ratings verified through one helper process")
}

do {
    try await testPipe()
} catch {
    FileHandle.standardError.write(Data("Pipe test failed: \(error)\n".utf8))
    exit(1)
}
