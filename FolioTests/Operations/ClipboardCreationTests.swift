#if os(macOS)
import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Folio

@MainActor
struct ClipboardCreationTests {
    private var folder: BrowserLocation {
        var location = FolioLocation()
        location.source.instanceID = "fixture"
        location.source.sourceID = "local"
        location.address.local.kind = .directory
        location.address.local.path = Data("/target".utf8)
        return BrowserLocation(location)
    }

    @Test func textIsFrozenAndNeverInterpretedAsAPathOrBatch() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let text = "file:///tmp/中文.txt\r\n第二行 🌅"
        #expect(board.setString(text, forType: .string))
        #expect(CreationPasteboard.supports(board))
        #expect(throws: ActionFailure.self) { try FileClipboard.read(board) }
        var draft = CreationDraft(name: "Notes", fileExtension: "tmp", clipboard: try CreationPasteboard.read(board))
        board.clearContents()
        #expect(board.setString("changed", forType: .string))
        let request = try draft.action(for: .newFile, in: folder).request(in: "fixture")
        #expect(request.kind == .createFile && request.name == "Notes.txt")
        #expect(request.destination == folder.fileLocation)
        #expect(request.sources.isEmpty && request.relativePaths.isEmpty)
        #expect(request.initialContent == Data(text.utf8))
        draft.clipboard?.select(.markdown)
        draft.name = "Readme.md"
        #expect(try draft.paths() == ["Readme.md"])
        #expect(throws: ActionFailure.self) { try draft.action(for: .newFolder, in: folder) }
        draft.isBatch = true
        #expect(throws: ActionFailure.self) { try draft.action(for: .newFile, in: folder) }
        draft.isBatch = false
        draft.clipboard = nil
        let blank = try draft.action(for: .newFile, in: folder).request(in: "fixture")
        #expect(!blank.hasInitialContent && blank.name == "Readme.md.tmp")
    }

    @Test func tiffAndTextAreDistinctChoicesAndPngKeepsPixels() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32))
        var pixel = [255, 0, 0, 255]
        image.setPixel(&pixel, atX: 0, y: 0)
        let item = NSPasteboardItem()
        item.setData(try #require(image.tiffRepresentation), forType: .tiff)
        item.setString("alternative", forType: .string)
        #expect(board.writeObjects([item]))
        var clipboard = try CreationPasteboard.read(board)
        #expect(clipboard.formats == [.text, .markdown, .png])
        #expect(clipboard.format == .png)
        clipboard.select(.text)
        #expect(clipboard.bytes == Data("alternative".utf8))
        clipboard.select(.png)
        let draft = CreationDraft(name: "Color", clipboard: clipboard)
        let request = try draft.action(for: .newFile, in: folder).request(in: "fixture")
        #expect(request.name == "Color.png")
        #expect(request.initialContent.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        let decoded = try #require(NSBitmapImageRep(data: request.initialContent))
        #expect(decoded.pixelsWide == 1 && decoded.pixelsHigh == 1)
        var actual = [Int](repeating: 0, count: decoded.samplesPerPixel)
        decoded.getPixel(&actual, atX: 0, y: 0)
        #expect(actual == pixel)
    }

    @Test func recognizesStructuredTextAndKeepsOriginalBytesAndUserNames() throws {
        for text in [##"{"title":"# not a heading,]", "items": [1,2]}"##, " \r\n[1, 2, 3]\n"] {
            let file = try ClipboardFile(text: text, png: nil)
            #expect(file.format == .json && file.formats.contains(.text))
            var draft = CreationDraft()
            draft.useClipboard(file)
            #expect(!draft.name.isEmpty)
            let request = try draft.action(for: .newClipboardFile, in: folder).request(in: "fixture")
            #expect(request.name == file.suggestedName + ".json")
            #expect(request.initialContent == Data(text.utf8))
            draft.useClipboard(nil)
            #expect(draft.name.isEmpty)
            #expect(throws: ActionFailure.self) { try draft.action(for: .newClipboardFile, in: folder) }
        }
        let source = "## ../项目/计划:第一期\r\n- [x] 完成"
        let file = try ClipboardFile(text: source, png: nil)
        #expect(file.format == .markdown && file.bytes == Data(source.utf8))
        #expect(file.suggestedName == "-项目-计划-第一期")
        var draft = CreationDraft(name: "Custom")
        draft.useClipboard(file)
        #expect(try draft.paths() == ["Custom.md"])
        draft.clipboard?.select(.text)
        #expect(try draft.paths() == ["Custom.txt"])
        draft.useClipboard(nil)
        #expect(draft.name == "Custom")
        for text in ["- 项目", "正文 **强调**", "[链接](https://example.com)", "```swift\nlet a = 1\n```",
                     "| Name | Age |\n| --- | --- |\n| Ann | 3 |"] {
            #expect(try ClipboardFile(text: text, png: nil).format == .markdown)
        }
    }

    @Test func tablesPreserveCSVAndConvertQuotedTabularDataWithoutTruncation() throws {
        let csv = "名字,备注,数量\r\n甲,\"a,\"\"b\"\"\n新行\",2\r\n"
        let numbered = try ClipboardFile(text: "#\t名称\n1\t甲", png: nil)
        #expect(numbered.format == .csv && numbered.bytes == Data("#,名称\n1,甲".utf8))
        let emphasis = "名称,备注\n甲,**重要**"
        let marked = try ClipboardFile(text: emphasis, png: nil)
        #expect(marked.format == .csv && marked.bytes == Data(emphasis.utf8))
        let original = try ClipboardFile(text: csv, png: nil)
        #expect(original.format == .csv && original.bytes == Data(csv.utf8))
        let tsv = "名字\t备注\t数量\r\n甲\ta,\"b\"\t2\r\n乙\t\"多行\n含\t制表符\"\t\r\n"
        let converted = "名字,备注,数量\r\n甲,\"a,\"\"b\"\"\",2\r\n乙,\"多行\n含\t制表符\",\r\n"
        var file = try ClipboardFile(text: tsv, png: nil)
        #expect(file.format == .csv && file.bytes == Data(converted.utf8))
        file.select(.text)
        #expect(file.bytes == Data(tsv.utf8))
        let many = String(repeating: "a\tb\n", count: 5000)
        #expect(try ClipboardFile(text: many, png: nil).bytes == Data(many.replacingOccurrences(of: "\t", with: ",").utf8))
    }

    @Test func webLinksUsePropertyListsAndTextAlternativesStayFrozen() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let link = "https://example.com/a?x=1&y=2#part"
        for type in [NSPasteboard.PasteboardType.URL, .string] {
            board.clearContents()
            #expect(board.setString(link, forType: type))
            #expect(CreationPasteboard.supports(board))
            var draft = CreationDraft()
            draft.useClipboard(try CreationPasteboard.read(board))
            board.clearContents()
            let request = try draft.action(for: .newClipboardFile, in: folder).request(in: "fixture")
            #expect(request.name == "example.com.webloc")
            let plist = try PropertyListSerialization.propertyList(from: request.initialContent, format: nil)
            #expect(plist as? [String: String] == ["URL": link])
            draft.clipboard?.select(.text)
            #expect(draft.clipboard?.bytes == Data(link.utf8))
        }
    }

    @Test func nativeTextTypesAndMultipleItemsRespectPasteboardBoundaries() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let examples: [(String, String, ClipboardFile.Format)] = [
            (UTType.json.identifier, "{\"count\": 1}", .json),
            (UTType.commaSeparatedText.identifier, "Name,Count\nA,1", .csv),
            (UTType.tabSeparatedText.identifier, "Name\tCount\nA\t1", .csv),
            ("net.daringfireball.markdown", "没有标记的段落", .markdown)
        ]
        for (id, text, format) in examples {
            board.clearContents()
            #expect(board.setData(Data(text.utf8), forType: .init(id)))
            #expect(try CreationPasteboard.read(board).format == format)
        }
        let mixed = "A\tB,C\nx\ty,z"
        for (id, expected) in [(UTType.commaSeparatedText.identifier, mixed),
                               (UTType.tabSeparatedText.identifier, "A,\"B,C\"\nx,\"y,z\"")] {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("alternative", forType: .string)
            item.setString(mixed, forType: .init(id))
            #expect(board.writeObjects([item]))
            let file = try CreationPasteboard.read(board)
            #expect(file.format == .csv && file.bytes == Data(expected.utf8))
        }
        let items = ["A", "B"].map { value in
            let item = NSPasteboardItem()
            item.setString(value, forType: .string)
            return item
        }
        board.clearContents()
        #expect(board.writeObjects(items))
        #expect(!CreationPasteboard.supports(board))
        #expect(throws: ActionFailure.self) { try CreationPasteboard.read(board) }
    }

    @Test func ambiguousOrInvalidInputStaysPlainText() throws {
        for text in ["普通文本", "file:///tmp/name", "https://", "javascript:alert(0)", "https://a.com more",
                     "https://a.com\nhttps://b.com", "{bad}", "[1, ]", "https://.", "https://a%20b.com", "2026", "hello, world", "a,b\n1,2,3",
                     "x,y\n\"open,1", "a\tb\nmissing"] {
            let file = try ClipboardFile(text: text, png: nil)
            #expect(file.format == .text, "\(text)")
            #expect(file.bytes == Data(text.utf8))
            #expect(file.formats == [.text, .markdown])
        }
    }

    @Test func emptyUnsupportedOrFileRepresentationsDoNotSupplyContent() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(!CreationPasteboard.supports(board))
        for excluded in [FileClipboard.reference, .fileURL] {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("file:///tmp/item", forType: excluded)
            item.setString("item", forType: .string)
            #expect(board.writeObjects([item]))
            #expect(!CreationPasteboard.supports(board))
            #expect(throws: ActionFailure.self) { try CreationPasteboard.read(board) }
        }
        board.clearContents()
        board.setData(Data([1, 2]), forType: .png)
        #expect(throws: ActionFailure.self) { try CreationPasteboard.read(board) }
        #expect(throws: ActionFailure.self) { try ClipboardFile(text: "", png: nil) }
        #expect(throws: ActionFailure.self) { try ClipboardFile(text: String(repeating: "a", count: 4_000_001), png: nil) }
    }
}
#endif
