import Foundation
import Testing
@testable import DuckSort

struct XMLSidecarTests {
    private let service = XMPTaggingService()
    private let packet = """
    <?xpacket begin="" id="test"?>
    <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
           xmlns:p="http://ns.adobe.com/xap/1.0/" xmlns:xmp="urn:someone-else"
           xmlns:d="http://purl.org/dc/elements/1.1/" xmlns:m="http://ns.adobe.com/xmp/1.0/DynamicMedia/">
      <!-- <rdf:Description xmp:Rating="1"/> -->
      <r:Description r:about="" xmp:Rating="2" xmp:name="雪 > ☀">
        <xmp:history><r:Description p:Rating="1"/></xmp:history>
        <xmp:notes><![CDATA[<p:Rating>1</p:Rating>]]></xmp:notes>
      </r:Description>
      <r:Description r:about="" p:Rating = '4'>
        <m:pick>1</m:pick>
        <d:description><r:Alt>
          <r:li xml:lang="fr">Canard</r:li>
          <r:li xml:lang="x-default">Duck &amp; lake</r:li>
        </r:Alt></d:description>
        <d:subject><r:Bag><r:li>Snow &#x26; ice</r:li><r:li>Bird</r:li></r:Bag></d:subject>
      </r:Description>
    </r:RDF>
    <?xpacket end="w"?>
    """

    private func withPacket(_ xml: String, check: (PhotoSet, URL) throws -> Void) throws {
        let dir = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Duck.xmp")
        try Data(xml.utf8).write(to: file)
        try check(PhotoSet(baseName: "Duck", mediaFiles: [dir.appendingPathComponent("Duck.jpg")], editPath: nil), file)
    }

    @Test func editsOnlyTopLevelValuesByNamespace() throws {
        try withPacket(packet) { photo, file in
            let data = service.readSidecarData(from: photo)
            #expect(data.rating == 4)
            #expect(data.pick == 1)
            #expect(data.description == "Duck & lake")
            #expect(data.tags == ["Snow & ice", "Bird"])
            try service.updatePermanentTags(rating: 5, pick: -1, for: photo)
            let expected = packet.replacingOccurrences(of: "'4'", with: "'5'")
                .replacingOccurrences(of: "<m:pick>1", with: "<m:pick>-1")
            #expect(try Data(contentsOf: file) == Data(expected.utf8))
        }
    }

    @Test func preservesLocalizedCaptionsAndUnchangedKeywords() throws {
        try withPacket(packet) { photo, file in
            try service.updateCaption("🐦 <& $1", for: photo)
            try service.applyTagNames(["Snow & ice", "Bird"], to: photo)
            let expected = packet.replacingOccurrences(of: "Duck &amp; lake", with: "🐦 &lt;&amp; $1")
            #expect(try Data(contentsOf: file) == Data(expected.utf8))
            try service.applyTagNames(["Snow & ice", "New"], to: photo)
            let changed = try String(contentsOf: file, encoding: .utf8)
            #expect(changed.contains("<r:li>Snow &#x26; ice</r:li>"))
            #expect(service.readSidecarData(from: photo).tags == ["Snow & ice", "New"])
            try service.updateCaption(nil, for: photo)
            #expect(try String(contentsOf: file, encoding: .utf8).contains(">Canard</r:li>"))
        }
    }

    @Test func noOpDoesNotReplaceTheFile() throws {
        try withPacket(packet) { photo, file in
            let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
            try service.updatePermanentTags(rating: 4, pick: 1, for: photo)
            #expect(try Data(contentsOf: file) == Data(packet.utf8))
            let after = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
            #expect(before != nil && before == after)
        }
    }

    @Test(arguments: [
        #"<rdf:Description missing:Rating="3"/>"#,
        #"<rdf:Description xmp:Rating="2">"#,
        #"<rdf:Description xmp:Rating="2"><xmp:Rating>3</xmp:Rating></rdf:Description>"#,
        #"<rdf:Description><xmp:Rating><rdf:value>2</rdf:value></xmp:Rating></rdf:Description>"#,
        #"<rdf:Description xmp:Rating="2"/><rdf:Description rdf:about="urn:other"/>"#
    ])
    func refusesUnsafeUpdates(_ body: String) throws {
        let xml = #"<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:xmp="http://ns.adobe.com/xap/1.0/">\#(body)</rdf:RDF>"#
        try withPacket(xml) { photo, file in
            #expect(throws: SidecarError.self) { try service.updatePermanentTags(rating: 5, pick: 1, for: photo) }
            let saved = try Data(contentsOf: file)
            #expect(saved == Data(xml.utf8))
        }
    }

    @Test func addsFieldsWithoutRebindingAnExistingPrefix() throws {
        let xml = #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:xmp="urn:other" xmp:Rating="1"/>"#
        try withPacket(xml) { photo, file in
            try service.updatePermanentTags(rating: 4, pick: 1, for: photo)
            try service.updateCaption("Mallard", for: photo)
            let result = try String(contentsOf: file, encoding: .utf8)
            #expect(result.contains(#"xmp:Rating="1""#))
            #expect(result.contains(#"xml:lang="x-default""#))
            #expect(service.readSidecarData(from: photo).rating == 4)
            #expect(try XMLDocument(contentsOf: file).rootElement() != nil)
        }
    }

    @Test func readsStructuredExifAndPreservesItOnExport() throws {
        let xml = """
        <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <r:Description xmlns:e="http://ns.adobe.com/exif/1.0/"
                         xmlns:t="http://ns.adobe.com/tiff/1.0/" t:Model="A &amp; B">
            <e:Flash r:parseType="Resource"><e:Fired>True</e:Fired></e:Flash>
            <e:ISOSpeedRatings><r:Seq><r:li>1600</r:li></r:Seq></e:ISOSpeedRatings>
          </r:Description>
        </r:RDF>
        """
        try withPacket(xml) { _, file in
            let info = MetadataReader().metadata(for: file)
            #expect(info.cameraModel == "A & B")
            #expect(info.iso == 1600)
            #expect(info.flashFired == true)
            let output = file.deletingLastPathComponent().appendingPathComponent("export.jpg")
            let payload = SidecarPayload(tagNames: ["Snow & ice"],
                                        capture: MetadataSnapshot(cameraModel: "Other", iso: 100, rating: 5),
                                        iptc: IPTCMetadata(creatorName: "A & B"))
            try service.writeExportSidecar(payload, besideDestinationFile: output, mergingSourceSidecar: file)
            let copy = output.deletingPathExtension().appendingPathExtension("xmp")
            let result = try String(contentsOf: copy, encoding: .utf8)
            let exported = MetadataReader().metadata(for: copy)
            #expect(exported.iso == 1600)
            #expect(exported.cameraModel == "A & B")
            #expect(exported.rating == 5)
            #expect(exported.keywords == ["Snow & ice"])
            #expect(result.contains("<rdf:li>A &amp; B</rdf:li>"))
            #expect(try String(contentsOf: file, encoding: .utf8) == xml)
        }
    }

    @Test func rejectsInvalidCharactersWhenCreatingSidecars() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Duck.jpg")
        let photo = PhotoSet(baseName: "Duck", mediaFiles: [file], editPath: nil)
        #expect(throws: SidecarError.self) { try service.updateCaption("bad\u{01}", for: photo) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Duck.xmp").path))
    }

    @Test func rejectsDTDWithoutChangingInput() throws {
        try withPacket("<!DOCTYPE rdf:RDF [<!ENTITY value 'duck'>]>" + packet) { photo, _ in
            #expect(throws: SidecarError.self) { try service.updateCaption("new", for: photo) }
        }
    }

    @Test func preservesBOMAndLineEndings() throws {
        let xml = "\u{feff}" + packet.replacingOccurrences(of: "\n", with: "\r\n")
        try withPacket(xml) { photo, file in
            try service.updatePermanentTags(rating: 2, pick: 1, for: photo)
            let saved = try Data(contentsOf: file)
            #expect(saved == Data(xml.replacingOccurrences(of: "'4'", with: "'2'").utf8))
        }
    }

    @Test func refusesToEraseUnknownKeywordQualifiers() throws {
        let xml = packet.replacingOccurrences(of: "<r:li>Bird", with: "<r:li xmp:id='a'>Bird")
        try withPacket(xml) { photo, file in
            #expect(throws: SidecarError.self) { try service.clear(for: photo) }
            let saved = try Data(contentsOf: file)
            #expect(saved == Data(xml.utf8))
        }
    }

    @Test func keepsUnrelatedPacketDataThroughMultipleEdits() throws {
        let history = """
        <mm:History xmlns:mm="http://ns.adobe.com/xap/1.0/mm/"><r:Seq>
          <r:li r:parseType="Resource" xmlns:s="http://ns.adobe.com/xap/1.0/sType/ResourceEvent#">
            <s:action>saved</s:action><s:parameters>α &amp; β</s:parameters>
          </r:li>
        </r:Seq></mm:History>
        """
        let xml = packet.replacingOccurrences(of: "<xmp:history>", with: history + "<xmp:history>")
        try withPacket(xml) { photo, file in
            try service.updatePermanentTags(rating: 5, pick: nil, for: photo)
            try service.updateCaption("夕方", for: photo)
            try service.applyTagNames(["Photo"], to: photo)
            let saved = try String(contentsOf: file, encoding: .utf8)
            #expect(saved.contains(history))
            #expect(saved.contains("<r:Description p:Rating=\"1\"/>"))
            #expect(saved.hasSuffix("<?xpacket end=\"w\"?>"))
            let data = service.readSidecarData(from: photo)
            #expect(data.rating == 5 && data.pick == nil)
            #expect(data.tags == ["Photo"])
            #expect(data.description == "夕方")
        }
    }
}
