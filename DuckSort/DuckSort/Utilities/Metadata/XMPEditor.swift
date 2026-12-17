import Foundation

/// Edits refer to the unmodified packet. A failed edit never reaches the writer.
struct XMPEditor {
    private typealias Element = XMPDocument.Element
    private let document: XMPDocument
    private let url: URL
    private var patches: [(range: Range<Int>, text: String)] = []
    private var declarations: [String: String] = [:]
    private var attributes = ""
    private var properties = ""

    init(_ document: XMPDocument, at url: URL) throws {
        self.document = document
        self.url = url
        let subjects = Set(document.descriptions.map { $0.attributes["rdf:about"]?.value ?? "" })
        guard subjects.count == 1, document.descriptions.allSatisfy({
            $0.attributes["rdf:nodeID"] == nil && $0.attributes["rdf:ID"] == nil
        }) else { throw SidecarError.unsupportedXMP(url, reason: "uses multiple or non-standard RDF descriptions") }
    }

    private var owner: Element { document.descriptions[0] }

    /// Reuse the document's prefix when possible. Never shadow a binding on
    /// the description because that would change unrelated descendant names.
    private mutating func qualified(_ name: String) -> String {
        let parts = name.split(separator: ":", maxSplits: 1)
        let preferred = String(parts[0])
        guard parts.count == 2, let uri = XMPDocument.namespaces[preferred] else { return name }
        if let prefix = owner.scope.keys.sorted().first(where: { !$0.isEmpty && owner.scope[$0] == uri }) {
            return "\(prefix):\(parts[1])"
        }
        var prefix = preferred
        var suffix = 1
        while owner.scope[prefix] != nil {
            prefix = "\(preferred)\(suffix)"
            suffix += 1
        }
        declarations[prefix] = uri
        return "\(prefix):\(parts[1])"
    }

    private func field(_ name: String) throws -> (XMPDocument.Attribute?, Element?) {
        let names = name == "xmp:Rating" ? [name, "Rating"] : [name]
        let attrs = document.descriptions.flatMap { node in names.compactMap { node.attributes[$0] } }
        let nodes = names.flatMap { document.elements($0) }
        guard attrs.count + nodes.count <= 1 else {
            throw SidecarError.unsupportedXMP(url, reason: "contains duplicate \(name) fields")
        }
        return (attrs.first, nodes.first)
    }

    private static func escape(_ text: String) -> String {
        XMPTaggingService.escape(text).replacingOccurrences(of: "'", with: "&apos;")
    }

    mutating func scalar(_ name: String, _ value: String?, onlyIfMissing: Bool = false) throws {
        let (attribute, element) = try field(name)
        if onlyIfMissing && (attribute != nil || element != nil) { return }
        if let attribute {
            guard attribute.value != value else { return }
            patches.append((value == nil ? attribute.range : attribute.valueRange, value.map(Self.escape) ?? ""))
        } else if let element {
            guard element.children.isEmpty else {
                throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported \(name) structure")
            }
            if let value {
                try setText(value, in: element)
            } else {
                guard element.attributes.isEmpty else {
                    throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported \(name) structure")
                }
                patches.append((element.range, ""))
            }
        } else if let value {
            let key = qualified(name)
            attributes += " \(key)=\"\(Self.escape(value))\""
        }
    }

    private mutating func setText(_ text: String, in element: Element) throws {
        guard element.children.isEmpty else {
            throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported XMP structure")
        }
        guard element.value != text else { return }
        try setBody(XMPTaggingService.escape(text), in: element)
    }

    private mutating func setBody(_ body: String, in element: Element) throws {
        if element.empty {
            patches.append((element.insertion..<element.start.upperBound, ">\(body)</\(element.spelling)>"))
        } else {
            // A scalar containing comments or processing instructions cannot
            // safely be replaced with a single text span.
            guard !document.bytes[element.body].contains(60) else {
                throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported XMP structure")
            }
            patches.append((element.body, body))
        }
    }

    mutating func keywords(_ names: Set<String>) throws {
        let (attribute, field) = try field("dc:subject")
        guard attribute == nil else {
            throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported dc:subject structure")
        }
        if let field, let bag = field.children.first {
            guard field.children.count == 1, field.value.isEmpty, bag.name == "rdf:Bag", bag.value.isEmpty,
                  bag.children.allSatisfy({ $0.name == "rdf:li" && $0.children.isEmpty }) else {
                throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported dc:subject structure")
            }
            guard Set(bag.children.map(\.value)) != names else { return }
            if names.isEmpty {
                guard field.attributes.isEmpty, bag.attributes.isEmpty,
                      bag.children.allSatisfy({ $0.attributes.isEmpty }) else {
                    throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported dc:subject structure")
                }
            } else {
                for item in bag.children where !names.contains(item.value) {
                    guard item.attributes.isEmpty else {
                        throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported dc:subject structure")
                    }
                    patches.append((item.range, ""))
                }
                let additions = names.subtracting(bag.children.map(\.value))
                if !additions.isEmpty {
                    let li = bag.spelling.dropLast(3) + "li"
                    let items = additions.sorted().map { "<\(li)>\(XMPTaggingService.escape($0))</\(li)>" }.joined()
                    if bag.empty { try setBody(items, in: bag) }
                    else { patches.append((bag.body.upperBound..<bag.body.upperBound, items)) }
                }
                return
            }
        }
        if names.isEmpty {
            if let field { patches.append((field.range, "")) }
            return
        }
        let bag = qualified("rdf:Bag")
        let li = qualified("rdf:li")
        let items = names.sorted().map { "<\(li)>\(XMPTaggingService.escape($0))</\(li)>" }.joined()
        let body = "<\(bag)>\(items)</\(bag)>"
        if let field {
            try setBody(body, in: field)
        } else {
            let subject = qualified("dc:subject")
            properties += "<\(subject)>\(body)</\(subject)>"
        }
    }

    mutating func caption(_ value: String?) throws {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let (attr, element) = try field("dc:description")
        if attr != nil {
            try scalar("dc:description", text.isEmpty ? nil : text)
            return
        }
        if let element, let alt = element.children.first {
            guard element.children.count == 1, alt.name == "rdf:Alt",
                  alt.children.allSatisfy({ $0.name == "rdf:li" && $0.children.isEmpty }) else {
                throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported dc:description structure")
            }
            let defaults = alt.children.filter { $0.attributes["xml:lang"]?.value == "x-default" }
            guard defaults.count <= 1 else {
                throw SidecarError.unsupportedXMP(url, reason: "contains duplicate default dc:description entries")
            }
            if let item = defaults.first {
                if text.isEmpty {
                    patches.append((alt.children.count == 1 ? element.range : item.range, ""))
                } else {
                    try setText(text, in: item)
                }
            } else if !text.isEmpty {
                let li = alt.spelling.dropLast(3) + "li"
                let item = "<\(li) xml:lang=\"x-default\">\(XMPTaggingService.escape(text))</\(li)>"
                if alt.empty { try setBody(item, in: alt) }
                else { patches.append((alt.body.lowerBound..<alt.body.lowerBound, item)) }
            }
        } else if let element {
            if text.isEmpty { patches.append((element.range, "")) }
            else { try setText(text, in: element) }
        } else if !text.isEmpty {
            let description = qualified("dc:description")
            let alt = qualified("rdf:Alt")
            let li = qualified("rdf:li")
            properties += "<\(description)><\(alt)><\(li) xml:lang=\"x-default\">\(XMPTaggingService.escape(text))</\(li)></\(alt)></\(description)>"
        }
    }

    mutating func mergeExport(_ payload: SidecarPayload) throws {
        if !payload.tagNames.isEmpty { try keywords(payload.tagNames) }
        if let text = payload.capture.caption { try caption(text) }
        if let rating = payload.capture.rating { try scalar("xmp:Rating", String(rating)) }
        if let pick = payload.capture.pick { try scalar("xmpDM:pick", String(pick)) }

        // The export template supplies missing camera fields and explicit IPTC
        // preferences. Never replace camera metadata already in the source.
        guard let template = XMPDocument(XMPTaggingService.exportXMP(payload)) else {
            throw SidecarError.notXMP(url)
        }
        let source = template.descriptions[0]
        for name in source.attributes.keys.sorted() where name.hasPrefix("exif:") || name.hasPrefix("tiff:") {
            try scalar(name, source.attributes[name]?.value, onlyIfMissing: true)
        }
        for node in source.children where node.name != "dc:subject" && node.name != "dc:description" {
            let (attribute, existing) = try field(node.name)
            guard attribute == nil else {
                throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported \(node.name) structure")
            }
            // Bind the template's prefixes locally so the source can use
            // different prefixes for the same vocabulary.
            let prefix = String(node.name.prefix { $0 != ":" })
            let bindings = [prefix, "rdf"].compactMap { key -> String? in
                guard let uri = node.scope[key], owner.scope[key] != uri else { return nil }
                return " xmlns:\(key)=\"\(uri)\""
            }.joined()
            var bytes = Array(template.bytes[node.range])
            bytes.insert(contentsOf: bindings.utf8, at: node.insertion - node.range.lowerBound)
            let xml = String(decoding: bytes, as: UTF8.self)
            if let existing { patches.append((existing.range, xml)) }
            else { properties += xml }
        }
    }

    mutating func result() throws -> String? {
        let bindings = declarations.keys.sorted().map { " xmlns:\($0)=\"\(declarations[$0]!)\"" }.joined()
        var opening = bindings + attributes
        var end = owner.insertion
        if !properties.isEmpty {
            if owner.empty {
                opening += ">\(properties)</\(owner.spelling)>"
                end = owner.start.upperBound
            } else {
                patches.append((owner.body.upperBound..<owner.body.upperBound, properties))
            }
        }
        if !opening.isEmpty { patches.append((owner.insertion..<end, opening)) }
        guard !patches.isEmpty else { return nil }
        var bytes = document.bytes
        var limit = bytes.count
        for patch in patches.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            guard patch.range.upperBound <= limit else {
                throw SidecarError.unsupportedXMP(url, reason: "uses an unsupported XMP structure")
            }
            bytes.replaceSubrange(patch.range, with: patch.text.utf8)
            limit = patch.range.lowerBound
        }
        let output = String(decoding: bytes, as: UTF8.self)
        try XMPDocument.validateOutput(output, at: url)
        return output
    }
}
