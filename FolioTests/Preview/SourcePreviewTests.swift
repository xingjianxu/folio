import Foundation
import Testing
@testable import Folio

struct SourcePreviewTests {
    @Test func byteOrderMarksNewlinesAndSplitCharacters() throws {
        let content = "中文\r\n🧭\r标题\n"
        for choice in [SourceEncoding.utf8, .littleEndian, .bigEndian] {
            let original = Data(choice.byteOrderMark) + (try #require(content.data(using: choice.encoding)))
            let text = PreviewText(bytes: original, truncated: false, name: "A.py")
            #expect(text.encoding == choice)
            #expect(text.value == content)
            #expect(text.bytes == original)
        }
        for choice in [SourceEncoding.utf8, .littleEndian, .bigEndian, .gb18030] {
            let data = try #require("前🧭".data(using: choice.encoding))
            for cut in 1...3 {
                #expect(choice.decode(data.dropLast(cut), truncated: true) == "前")
                #expect(choice.decode(data.dropLast(cut)) == nil)
            }
        }
        #expect(SourceEncoding.utf8.decode(Data([0x61, 0xff]), truncated: true) == nil)
        #expect(SourceEncoding.utf8.decode(Data([0xf4, 0xa1]), truncated: true) == nil)
        #expect(SourceEncoding.utf8.decode(Data([0, 1, 2])) == nil)
        #expect(SourceEncoding.utf8.decode(Data()) == "")
    }

    @Test func foldsSkipStringsAndCommentsAndPreserveOriginalNumbers() {
        let code = "struct Demo {\r\n  let s = \"}🧭\"\r\n  func f() {\r\n    /* } */ return 12 // {\r\n  }\r\n}\r\n"
        let document = SourceListing(code, name: "Source.SWIFT")
        #expect(document.folds == [0: 5, 2: 4])
        #expect(document.visibleRows(collapsed: [0, 2]) == [0, 5])
        #expect(document.visibleRows(collapsed: [2]) == [0, 1, 2, 4, 5])
        #expect(document.visibleRows(collapsed: []) == Array(0..<6))
        let source = code as NSString
        #expect(document.lines[2] == source.range(of: "  func").location)
        let strings = document.tokens.filter { $0.style == .string }
        #expect(strings.map { source.substring(with: $0.range) } == ["\"}🧭\""])
        #expect(document.tokens.filter { $0.style == .comment }.count == 2)
        #expect(document.tokens.contains { $0.style == .keyword && source.substring(with: $0.range) == "return" })
        #expect(document.tokens.contains { $0.style == .number && source.substring(with: $0.range) == "12" })
        #expect(document.text == code)
    }

    @Test func markupAndStructuredTextUseSourceFolds() {
        let html = SourceListing("<div>\n  <!-- </div> -->\n  <p>文本</p>\n</div>", name: "index.html")
        #expect(html.folds == [0: 3])
        #expect(html.tokens.filter { $0.style == .tag }.count == 4)
        let markdown = SourceListing("# 标题\n内容\n## 子标题\n结尾", name: "note.md")
        #expect(markdown.folds == [0: 4, 2: 4])
        #expect(markdown.visibleRows(collapsed: [0]) == [0])
        let json = SourceListing("{\n  \"key\": [\n    \"]\"\n  ]\n}", name: "A.json")
        #expect(json.folds == [0: 4, 1: 3])
        #expect(SourceListing("", name: "empty.md").tokens.isEmpty)
    }

    @Test func renderingIsBoundedAndInvalidBytesArePreserved() {
        let many = String(repeating: "1\n", count: SourceListing.lineLimit + 2)
        let listing = SourceListing(many, name: "many.js")
        #expect(listing.clipped)
        #expect(listing.lines.count == SourceListing.lineLimit)
        #expect(listing.text.utf16.count == 2 * SourceListing.lineLimit)
        let bytes = Data(repeating: 0xff, count: PreviewText.limit)
        let snapshot = PreviewText(bytes: bytes, truncated: true, name: "bad.swift")
        #expect(snapshot.value == nil)
        #expect(snapshot.bytes == bytes)
    }

    @MainActor @Test func authorizedWindowReinterpretsBytesWithoutWriting() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.swift"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "A.swift" })
            let file = root.appending(path: item.name)
            let content = "func demo() {\n  print(\"你好\")\n}\n"
            let bytes = try #require(content.data(using: SourceEncoding.gb18030.encoding))
            try bytes.write(to: file)
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            guard case .text(.source, let preview) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Missing source renderer")
                return
            }
            #expect(localFiles.context.localReads.isEmpty)
            #expect(preview.value == nil)
            let decoded = try #require(SourceEncoding.gb18030.decode(preview.bytes))
            #expect(decoded == content)
            let listing = SourceListing(decoded, name: preview.name)
            #expect(listing.visibleRows(collapsed: [0]) == [0, 2])
            #expect(SourceEncoding.latin1.decode(preview.bytes) != decoded)
            #expect(preview.bytes == bytes)
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}
