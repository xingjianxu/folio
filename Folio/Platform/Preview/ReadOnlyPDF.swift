#if os(macOS)
import PDFKit
import SwiftUI

// PDFKit has its own form, link, and file drop handling. Previews only
// navigate within the authorized in-memory document.
private final class ReadOnlyPDFDocument: PDFDocument {
    override var allowsDocumentChanges: Bool { false }
    override var allowsDocumentAssembly: Bool { false }
    override var allowsCommenting: Bool { false }
    override var allowsFormFieldEntry: Bool { false }
}

private final class ReadOnlyPDFView: PDFView {
    override func perform(_ action: PDFAction) {
        if let target = (action as? PDFActionGoTo)?.destination, target.page?.document === document {
            go(to: target)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let page = page(for: point, nearest: false),
           let annotation = page.annotation(at: convert(point, to: page)) {
            if let action = annotation.action { perform(action) }
            return
        }
        super.mouseDown(with: event)
    }
}

enum PDFPreviewFailure: String, Error {
    case damaged = "PDF 已损坏或格式无效"
    case locked = "PDF 受密码保护，请使用系统打开"
    case tooLarge = "PDF 超过 256 MiB，请使用系统打开"
}

@MainActor @Observable
final class PDFReader: NSObject, @preconcurrency PDFDocumentDelegate {
    struct Outline: Identifiable {
        struct Row {
            let label: String?
            let depth: Int
            let destination: PDFDestination?
        }

        let id = UUID()
        let rows: [Row]

        init(root: PDFOutline?) throws {
            var rows: [Row] = []
            func appendChildren(_ node: PDFOutline, depth: Int) throws {
                for index in 0..<node.numberOfChildren {
                    try Task.checkCancellation()
                    guard let child = node.child(at: index) else { continue }
                    rows.append(Row(label: child.label, depth: depth,
                                    destination: child.destination ?? (child.action as? PDFActionGoTo)?.destination))
                    if depth < 64 { try appendChildren(child, depth: depth + 1) }
                }
            }
            if let root { try appendChildren(root, depth: 0) }
            self.rows = rows
        }
    }

    let document: PDFDocument
    let view: PDFView
    let outline: Outline
    private(set) var matches: [PDFSelection] = []
    private(set) var matchIndex = 0
    private(set) var searching = false
    private(set) var searched = false

    private struct Prepared {
        let document: ReadOnlyPDFDocument
        let outline: Outline
    }

    static func open(_ data: Data) async throws -> PDFReader {
        PDFReader(try await prepare(data))
    }

    @concurrent
    private static func prepare(_ data: Data) async throws -> sending Prepared {
        guard let document = ReadOnlyPDFDocument(data: data) else { throw PDFPreviewFailure.damaged }
        guard !document.isLocked else { throw PDFPreviewFailure.locked }
        guard document.pageCount > 0, document.page(at: 0) != nil else { throw PDFPreviewFailure.damaged }
        try Task.checkCancellation()
        return Prepared(document: document, outline: try Outline(root: document.outlineRoot))
    }

    private init(_ prepared: Prepared) {
        let document = prepared.document
        self.document = document
        outline = prepared.outline
        view = ReadOnlyPDFView()
        super.init()
        view.acceptsDraggedFiles = false
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.document = document
        document.delegate = self
    }

    var pageNumber: Int {
        guard let page = view.currentPage, page.document === document else { return 1 }
        return document.index(for: page) + 1
    }

    func go(to number: Int) {
        guard (1...document.pageCount).contains(number), let page = document.page(at: number - 1) else { return }
        view.go(to: page)
    }

    func resetSearch() {
        searching = false
        searched = false
        if document.isFinding { document.cancelFindString() }
        matches.removeAll()
        matchIndex = 0
        view.highlightedSelections = nil
    }

    func find(_ query: String, backwards: Bool = false) {
        guard !query.isEmpty else { return }
        if !searched {
            guard !document.isFinding else { return }
            searched = true
            searching = true
            document.beginFindString(query, withOptions: .caseInsensitive)
        } else if !matches.isEmpty {
            matchIndex = (matchIndex + (backwards ? -1 : 1) + matches.count) % matches.count
            revealMatch()
        }
    }

    func didMatchString(_ instance: PDFSelection) {
        guard searching else { return }
        matches.append(instance)
        if matches.count == 1 { revealMatch() }
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        searching = false
    }

    private func revealMatch() {
        let match = matches[matchIndex]
        match.color = .findHighlightColor
        view.highlightedSelections = [match]
        view.go(to: match)
    }
}

struct PDFPages: NSViewRepresentable {
    let reader: PDFReader

    func makeNSView(context: Context) -> PDFView { reader.view }
    func updateNSView(_ view: PDFView, context: Context) {}
}

struct PDFThumbnails: NSViewRepresentable {
    let reader: PDFReader

    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView()
        view.maximumNumberOfColumns = 1
        view.thumbnailSize = NSSize(width: 60, height: 80)
        view.allowsDragging = false
        view.pdfView = reader.view
        return view
    }

    func updateNSView(_ view: PDFThumbnailView, context: Context) {}
}
#endif
