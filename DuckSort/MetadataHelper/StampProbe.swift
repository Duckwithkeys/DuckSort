// Run from the Swift package directory with swift MetadataHelper/StampProbe.swift PHOTO ...
// Stage a fresh folder for Photomator without writing to any source image.
import Foundation
import ImageIO

guard CommandLine.arguments.count > 1, !CommandLine.arguments.contains("--help") else {
    print("Usage: swift MetadataHelper/StampProbe.swift PHOTO ...\nCreates local copies and stamped exports under .build.")
    exit(CommandLine.arguments.count > 1 ? 0 : 2)
}

let manager = FileManager.default
let date = Date.now.formatted(.iso8601.year().month().day())
let name = "DuckSort-Bot-\(date)-Stamp-\(UUID().uuidString.prefix(8))"
let root = URL(fileURLWithPath: ".build", isDirectory: true).appendingPathComponent(name)
let output = root.appendingPathComponent(name)
try manager.createDirectory(at: output, withIntermediateDirectories: true)
print(output.path)

let packet = """
<x:xmpmeta xmlns:x="adobe:ns:meta/">
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
 xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/"
 xmlns:dc="http://purl.org/dc/elements/1.1/" xmp:Rating="4" xmpDM:pick="1">
<dc:subject><rdf:Bag><rdf:li>DuckSort</rdf:li><rdf:li>Test</rdf:li></rdf:Bag></dc:subject>
<dc:description><rdf:Alt><rdf:li xml:lang="x-default">Stamp test</rdf:li></rdf:Alt></dc:description>
</rdf:Description></rdf:RDF></x:xmpmeta>
"""
guard let edits = CGImageMetadataCreateFromXMPData(Data(packet.utf8) as CFData) else {
    fatalError("Invalid fixture packet")
}
let options = [kCGImageDestinationMetadata: edits, kCGImageDestinationMergeMetadata: true] as CFDictionary

var failed = false
for path in CommandLine.arguments.dropFirst() {
    let original = URL(fileURLWithPath: path)
    let local = root.appendingPathComponent(original.lastPathComponent)
    let target = output.appendingPathComponent(original.lastPathComponent)
    do {
        try manager.copyItem(at: original, to: local)
        let bytes = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(local as CFURL, nil),
              let type = CGImageSourceGetType(source) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let destination = CGImageDestinationCreateWithData(
            bytes, type, CGImageSourceGetCount(source), nil
        ) else {
            print("\(path): Image I/O could not create a destination for \(type)")
            failed = true
            continue
        }
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options, &error) else {
            if let error { throw error.takeRetainedValue() }
            throw CocoaError(.fileWriteUnknown)
        }
        try (bytes as Data).write(to: target, options: .withoutOverwriting)
        print(target.path)
    } catch {
        failed = true
        print("\(path): \(error)")
    }
}
exit(failed ? 1 : 0)
