#if os(macOS)
import PDFKit
import Testing
@testable import Folio

@MainActor
struct PDFPreviewTests {
    private func sample(withOutline: Bool = false) throws -> Data {
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: nil, nil))
        for title in ["Pine", "Maple", "Pine"] {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 36)])
            context.textPosition = CGPoint(x: 60, y: 600)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
        guard withOutline else { return data as Data }
        let source = try #require(PDFDocument(data: data as Data))
        let book = PDFDocument()
        for index in 0..<source.pageCount {
            book.insert(try #require(source.page(at: index)), at: index)
        }
        let root = PDFOutline()
        let chapter = PDFOutline()
        chapter.label = "Pine trails"
        chapter.destination = PDFDestination(page: try #require(book.page(at: 0)), at: .zero)
        root.insertChild(chapter, at: 0)
        let section = PDFOutline()
        section.label = "Map"
        section.destination = PDFDestination(page: try #require(book.page(at: 2)), at: .zero)
        chapter.insertChild(section, at: 0)
        book.outlineRoot = root
        return try #require(book.dataRepresentation())
    }

    @Test func galleryAndRestoredPaneUseIndependentReadOnlyViews() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Book.PDF"]) { browser, root in
            let item = try #require(browser.visibleItems.first { $0.name == "Book.PDF" })
            let reference = try SavedResource(#require(item.resource))
            let localFiles = try #require(browser.localFiles)
            let file = root.appending(path: item.name)
            let bytes = try sample(withOutline: true)
            try bytes.write(to: file)
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            guard case .pdf(.success(let first)) = try await request.load(item: item, localFiles: localFiles),
                  case .pdf(.success(let second)) = try await request.load(item: nil, localFiles: localFiles) else {
                Issue.record("Missing PDF reader")
                return
            }
            #expect(localFiles.context.localReads.isEmpty)
            #expect(first.view !== second.view)
            #expect(first.document !== second.document)
            #expect(first.document.documentURL == nil)
            #expect(first.document.pageCount == 3)
            #expect(first.outline.rows.map(\.label) == ["Pine trails", "Map"])
            #expect(first.outline.rows.map(\.depth) == [0, 1])
            #expect(first.outline.rows.last?.destination?.page === first.document.page(at: 2))
            #expect(!first.document.allowsDocumentChanges)
            #expect(!first.document.allowsFormFieldEntry)
            #expect(!first.document.allowsCommenting)
            #expect(!first.view.acceptsDraggedFiles)
            #expect(first.view.displayMode == .singlePageContinuous)
            #expect(first.view.displayDirection == .vertical)
            first.find("pine")
            for _ in 0..<100 where first.searching { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!first.searching)
            try #require(first.matches.count == 2)
            #expect(first.view.highlightedSelections?.first?.pages.first === first.document.page(at: 0))
            first.find("pine", backwards: true)
            #expect(first.view.highlightedSelections?.first?.pages.first === first.document.page(at: 2))
            #expect(second.matches.isEmpty)
            first.resetSearch()
            #expect(first.matches.isEmpty)
            #expect(first.view.highlightedSelections?.isEmpty != false)
            #expect(try Data(contentsOf: file) == bytes)
        }
    }

    @Test func invalidOversizedAndReplacedFilesDoNotFallBackToPaths() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Book.pdf"]) { browser, root in
            let item = try #require(browser.visibleItems.first { $0.name == "Book.pdf" })
            let localFiles = try #require(browser.localFiles)
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            let file = root.appending(path: item.name)
            try Data("Invalid".utf8).write(to: file)
            guard case .pdf(.failure(.damaged)) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Expected damaged PDF status")
                return
            }
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 256 * 1024 * 1024 + 1)
            try handle.close()
            guard case .pdf(.failure(.tooLarge)) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Expected size limit status")
                return
            }
            let moved = root.appending(path: "Moved.pdf")
            try FileManager.default.moveItem(at: file, to: moved)
            try sample().write(to: file)
            // Resource identity follows the original even when its old path now holds a valid PDF.
            guard case .pdf(.failure(.tooLarge)) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Reader opened a different resource at the original path")
                return
            }
            try FileManager.default.removeItem(at: moved)
            await #expect(throws: (any Error).self) { try await request.load(item: item, localFiles: localFiles) }
            #expect(localFiles.context.localReads.isEmpty)
        }
    }
}
#endif
