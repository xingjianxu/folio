import Foundation
import Testing
@testable import Folio

struct StructuredPreviewTests {
    private func parse(_ source: String, ext: String = "json") throws -> StructuredPreview {
        try StructuredPreview(PreviewText(bytes: Data(source.utf8), truncated: false, name: "Test." + ext))
    }

    @Test func orderedJSONRetainsDuplicateKeysLargeNumbersAndEscapes() throws {
        let json = #"{"region":[{"na\u006de":"\u4eac都","id":1234567890123456789012345,"id":-0.1e+3}],"active":true}"#
        let document = try parse("\r\n" + json + "\t", ext: "JSON")
        #expect(document.nodes.map(\.key) == ["JSON", "region", "[0]", "name", "id", "id", "active"])
        #expect(document.nodes.map(\.value) == ["{2}", "[1]", "{3}", "\"京都\"", "1234567890123456789012345", "-0.1e+3", "true"])
        #expect(document.nodes.filter(\.hasChildren).map(\.id) == [0, 1, 2])
        #expect(document.rows(expanded: [], query: "").visible.map(\.id) == [0])
        #expect(document.rows(expanded: [0], query: "").visible.map(\.id) == [0, 1, 6])
        #expect(document.rows(expanded: [0, 1], query: "").visible.map(\.id) == [0, 1, 2, 6])
        #expect(document.rows(expanded: [], query: "京都").visible.map(\.id) == [0, 1, 2, 3])
        let ids = document.rows(expanded: [], query: "ID")
        #expect(ids.visible.map(\.id) == [0, 1, 2, 4, 5])
        #expect(ids.matches == [4, 5])
        #expect(document.rows(expanded: [0], query: "missing").visible.isEmpty)
        #expect(document.formatted.text.hasPrefix("{\n  \"region\": [\n    {"))
        #expect(document.formatted.text.filter { !$0.isWhitespace } == json)
        #expect(try parse("null").nodes.first?.value == "null")
        #expect(try parse(#""́accent""#).nodes.first?.value == #""́accent""#)
        #expect(try parse(#"{"a":2,"b":3}"#).rows(expanded: [], query: "2").matches == [1])
        #expect(try parse("[{}, [], false]").formatted.text == "[\n  {},\n  [],\n  false\n]")
    }

    @Test func xmlFindsAttributesRepeatedElementsAndMixedContent() throws {
        let source = #"<list><book id="42">A &amp; B</book><book><![CDATA[1<2]]></book>after</list>"#
        let document = try parse(source, ext: "XML")
        #expect(document.nodes.map(\.key) == ["list", "book", "@id", "book", "#text"])
        #expect(document.nodes.map(\.value) == ["2 个子元素", "A & B", "42", "1<2", "after"])
        #expect(document.rows(expanded: [], query: "42").visible.map(\.id) == [0, 1, 2])
        #expect(document.rows(expanded: [], query: "book").matches == [1, 3])
        #expect(document.formatted.text.contains("<list>\n"))
        #expect(document.formatted.text.contains("A &amp; B"))
        #expect(document.formatted.text.contains("<![CDATA[1<2]]>"))
    }

    @Test func rejectsDoctypeBeforeResolvingAnyEntityIncludingUTF16() throws {
        let inputs = [
            #"<!DOCTYPE r SYSTEM "file:///unavailable.dtd"><r/>"#,
            #"<!DOCTYPE r [<!ENTITY external SYSTEM "file:///unavailable.txt">]><r>&external;</r>"#,
            #"<!DOCTYPE r [<!ENTITY text "abc">]><r>&text;</r>"#
        ]
        for source in inputs {
            for encoding in [SourceEncoding.utf8, .littleEndian, .bigEndian] {
                let bytes = Data(encoding.byteOrderMark) + (try #require(source.data(using: encoding.encoding)))
                let text = PreviewText(bytes: bytes, truncated: false, name: "Sample.xml")
                #expect(throws: StructuredPreview.Failure.dtd) { try StructuredPreview(text) }
            }
        }
    }

    @Test func refusesTruncationMalformedSyntaxAndInvalidBytes() {
        let truncated = PreviewText(bytes: Data("[]".utf8), truncated: true, name: "Big.json")
        #expect(throws: StructuredPreview.Failure.truncated) { try StructuredPreview(truncated) }
        let invalid = PreviewText(bytes: Data([0xff, 0x00]), truncated: false, name: "Broken.xml")
        #expect(throws: StructuredPreview.Failure.invalid) { try StructuredPreview(invalid) }
        for sample in ["", "[1,]", "[1 2]", "01", "null false", "\"bad\\x\"", "{", "{\"name\":}", "1e+"] {
            #expect(throws: StructuredPreview.Failure.invalid) { try parse(sample) }
        }
        for sample in ["<x>", "<a><b></a>", "<x>&missing;</x>", "<a/><b/>"] {
            #expect(throws: StructuredPreview.Failure.invalid) { try parse(sample, ext: "xml") }
        }
    }

    @MainActor @Test func galleryAndRestoredPaneUseTheSameAuthorizedXMLBytes() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Sample.xml"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Sample.xml" })
            let file = root.appending(path: item.name)
            let bytes = Data([0xff, 0xfe]) + (try #require("<r><title>城市</title></r>".data(using: .utf16LittleEndian)))
            try bytes.write(to: file)
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            for input in [item, nil] {
                guard case .text(.structured, let text) = try await request.load(item: input, localFiles: localFiles) else {
                    Issue.record("Expected structured preview")
                    return
                }
                #expect(localFiles.context.localReads.isEmpty)
                #expect(text.bytes == bytes)
                let document = try StructuredPreview(text)
                #expect(document.rows(expanded: [], query: "城市").visible.map(\.key) == ["r", "title"])
            }
            #expect(try Data(contentsOf: file) == bytes)
        }
    }

    @Test func depthAndWidthAreBounded() throws {
        for (ext, open, close) in [("json", "[", "]"), ("xml", "<x>", "</x>")] {
            func nested(_ depth: Int) -> String {
                String(repeating: open, count: depth) + "0" + String(repeating: close, count: depth)
            }
            #expect(try parse(nested(StructuredPreview.depthLimit), ext: ext).nodes.count >= StructuredPreview.depthLimit)
            #expect(throws: StructuredPreview.Failure.depth) { try parse(nested(5000), ext: ext) }
        }
        let declaration = #"<?xml version="1.0" encoding="ISO-8859-1"?>"#
        #expect(try parse(declaration + "<r>text</r>", ext: "xml").nodes.first?.value == "text")
        let deep = String(repeating: "<r>", count: 5000) + String(repeating: "</r>", count: 5000)
        #expect(throws: StructuredPreview.Failure.depth) { try parse(declaration + deep, ext: "xml") }
        let many = StructuredPreview.nodeLimit
        #expect(throws: StructuredPreview.Failure.nodes) { try parse("[" + String(repeating: "0,", count: many) + "1]") }
        #expect(throws: StructuredPreview.Failure.nodes) { try parse("<r>" + String(repeating: "<a/>", count: many) + "</r>", ext: "xml") }
    }
}
