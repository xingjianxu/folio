#if os(macOS)
import AppKit
import Testing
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
