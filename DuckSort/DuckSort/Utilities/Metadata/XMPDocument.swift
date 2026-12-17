import Foundation

/// A parsed view over the original UTF-8 packet. Only direct properties of
/// top-level RDF descriptions belong to the photo. History and region records
/// can contain their own descriptions with identically named properties.
final class XMPDocument: NSObject, XMLParserDelegate {
    static let namespaces = [
        "rdf": "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
        "x": "adobe:ns:meta/",
        "xmp": "http://ns.adobe.com/xap/1.0/",
        "xmpDM": "http://ns.adobe.com/xmp/1.0/DynamicMedia/",
        "dc": "http://purl.org/dc/elements/1.1/",
        "lr": "http://ns.adobe.com/lightroom/1.0/",
        "exif": "http://ns.adobe.com/exif/1.0/",
        "exifEX": "http://cipa.jp/exif/1.0/",
        "aux": "http://ns.adobe.com/exif/1.0/aux/",
        "tiff": "http://ns.adobe.com/tiff/1.0/",
        "photoshop": "http://ns.adobe.com/photoshop/1.0/",
        "Iptc4xmpCore": "http://iptc.org/std/Iptc4xmpCore/2008-02-29/",
        "xmpRights": "http://ns.adobe.com/xap/1.0/rights/",
        "xml": "http://www.w3.org/XML/1998/namespace"
    ]
    private static let prefixes = Dictionary(uniqueKeysWithValues: namespaces.map { ($1, $0) })

    struct Attribute {
        let value: String
        let range: Range<Int>
        let valueRange: Range<Int>
    }

    final class Element {
        let name: String
        let spelling: String
        let scope: [String: String]
        let start: Range<Int>
        let empty: Bool
        var end: Range<Int>
        var attributes: [String: Attribute] = [:]
        var children: [Element] = []
        var text = ""
        var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var range: Range<Int> { start.lowerBound..<end.upperBound }
        var body: Range<Int> { start.upperBound..<end.lowerBound }
        var insertion: Int { start.upperBound - (empty ? 2 : 1) }

        init(_ name: String, spelling: String, scope: [String: String], start: Range<Int>, empty: Bool) {
            self.name = name
            self.spelling = spelling
            self.scope = scope
            self.start = start
            self.empty = empty
            end = start.upperBound..<start.upperBound
        }
    }

    let bytes: [UInt8]
    private var cursor = 0
    private var stack: [Element] = []
    private var root: Element?
    private var declarations: [String: String] = [:]
    private(set) var descriptions: [Element] = []

    static func validateOutput(_ xml: String, at url: URL) throws {
        // Generated packets and patches contain only escaped values. Validate
        // the final XML without rebuilding the source index a second time.
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil else { throw SidecarError.notXMP(url) }
    }

    init?(_ xml: String) {
        let data = Data(xml.utf8)
        // XMP needs no DTD. Reject declarations before any entity expansion.
        guard data.range(of: Data("<!DOCTYPE".utf8)) == nil else { return nil }
        bytes = Array(data)
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil, stack.isEmpty, let root else { return nil }
        if root.name == "rdf:Description" {
            descriptions = [root]
        } else {
            let graphs = root.name == "x:xmpmeta" ? root.children.filter { $0.name == "rdf:RDF" } : [root]
            guard graphs.count == 1, graphs[0].name == "rdf:RDF" else { return nil }
            descriptions = graphs[0].children.filter { $0.name == "rdf:Description" }
        }
        guard !descriptions.isEmpty else { return nil }
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        declarations[prefix] = namespaceURI
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes values: [String: String]) {
        guard stack.count < 128, let tag = nextTag() else { parser.abortParsing(); return }
        var scope = stack.last?.scope ?? ["xml": Self.namespaces["xml"]!]
        for (key, uri) in declarations { scope[key] = uri }
        declarations.removeAll(keepingCapacity: true)
        let spelling = qName ?? elementName
        let name = Self.canonical(elementName, uri: namespaceURI)
        let node = Element(name, spelling: spelling, scope: scope, start: tag, empty: bytes[tag.upperBound - 2] == 47)
        guard bytes[tag].dropFirst().starts(with: spelling.utf8),
              indexAttributes(node, values: values) else { parser.abortParsing(); return }
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard let node = stack.popLast() else { parser.abortParsing(); return }
        if !node.empty {
            guard let tag = nextTag(), bytes[tag].starts(with: "</\(node.spelling)".utf8) else {
                parser.abortParsing()
                return
            }
            node.end = tag
        }
    }

    private static func canonical(_ local: String, uri: String?) -> String {
        guard let uri, !uri.isEmpty else { return local }
        return (prefixes[uri] ?? "{\(uri)}") + ":" + local
    }

    // XMLParser supplies decoded values and namespace bindings but no source
    // offsets. Locate only the markup corresponding to each parser callback.
    private func nextTag() -> Range<Int>? {
        while let start = bytes[cursor...].firstIndex(of: 60) {
            let tail = bytes[start...]
            let terminator: String
            if tail.starts(with: "<!--".utf8) { terminator = "-->" }
            else if tail.starts(with: "<![CDATA[".utf8) { terminator = "]]>" }
            else if tail.starts(with: "<?".utf8) { terminator = "?>" }
            else {
                var quote: UInt8?
                for index in tail.indices {
                    let byte = bytes[index]
                    if let delimiter = quote {
                        if byte == delimiter { quote = nil }
                    } else if byte == 34 || byte == 39 {
                        quote = byte
                    } else if byte == 62 {
                        cursor = index + 1
                        return start..<cursor
                    }
                }
                return nil
            }
            guard let end = tail.dropFirst(2).firstRange(of: terminator.utf8) else { return nil }
            cursor = end.upperBound
        }
        return nil
    }

    private func indexAttributes(_ node: Element, values: [String: String]) -> Bool {
        var index = node.start.lowerBound + 1 + node.spelling.utf8.count
        let limit = node.insertion
        while index < limit {
            let start = index
            while index < limit && bytes[index] <= 32 { index += 1 }
            if index == limit { break }
            let key = index
            while index < limit && bytes[index] > 32 && bytes[index] != 61 { index += 1 }
            let spelling = String(decoding: bytes[key..<index], as: UTF8.self)
            guard let open = bytes[index..<limit].firstIndex(where: { $0 == 34 || $0 == 39 }),
                  let close = bytes[(open + 1)..<limit].firstIndex(of: bytes[open]) else { return false }
            index = close + 1
            if spelling == "xmlns" || spelling.hasPrefix("xmlns:") { continue }
            guard let value = values[spelling] else { return false }
            var name = spelling
            if let colon = spelling.firstIndex(of: ":") {
                guard let uri = node.scope[String(spelling[..<colon])] else { return false }
                name = Self.canonical(String(spelling[spelling.index(after: colon)...]), uri: uri)
            }
            guard node.attributes[name] == nil else { return false }
            node.attributes[name] = Attribute(value: value, range: start..<index, valueRange: (open + 1)..<close)
        }
        return true
    }

    func elements(_ name: String) -> [Element] {
        descriptions.flatMap { $0.children.filter { $0.name == name } }
    }

    func value(_ name: String) -> String? {
        for node in descriptions {
            if let attribute = node.attributes[name] { return attribute.value }
            if let child = node.children.first(where: { $0.name == name }) {
                if let first = child.children.first, first.name == "rdf:Seq" { return first.children.first?.value }
                if !child.value.isEmpty { return child.value }
            }
        }
        return nil
    }

    var rating: Int? { (value("xmp:Rating") ?? value("Rating")).flatMap(Int.init) }
    var pick: Int? { value("xmpDM:pick").flatMap(Int.init) }

    var flashFired: String? {
        for flash in elements("exif:Flash") {
            let resource = flash.children.first(where: { $0.name == "rdf:Description" }) ?? flash
            if let fired = resource.attributes["exif:Fired"]?.value ??
                resource.children.first(where: { $0.name == "exif:Fired" })?.value {
                return fired
            }
        }
        return value("exif:Fired") ?? value("Fired")
    }

    var caption: String? {
        if let alt = elements("dc:description").first?.children.first, alt.name == "rdf:Alt" {
            let item = alt.children.first { $0.attributes["xml:lang"]?.value == "x-default" } ?? alt.children.first
            return item?.value
        }
        return value("dc:description")
    }

    var keywords: Set<String> {
        var result = Set<String>()
        for name in ["dc:subject", "lr:hierarchicalSubject"] {
            for field in elements(name) {
                if field.children.isEmpty {
                    for part in field.text.split(whereSeparator: { $0 == "," || $0 == ";" }) {
                        result.insert(part.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                for item in field.children.flatMap(\.children) where item.name == "rdf:li" {
                    result.insert(item.value)
                    if name == "lr:hierarchicalSubject", let leaf = item.value.split(separator: "|").last {
                        result.insert(leaf.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            }
        }
        result.remove("")
        return result
    }
}
