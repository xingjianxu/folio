#if os(macOS)
import SwiftUI

/// Shift-painting additional rows is local to the current drag. Never change
/// the source pasteboard, a file move proposal or the browser's selection.
@MainActor
struct ShelfDragSelection {
    private(set) var items: [BrowserItem]

    init(_ items: [BrowserItem]) { self.items = items }

    mutating func append(_ item: BrowserItem) {
        guard let resource = item.resource,
              resource.id.source == items.first?.resource?.id.source,
              !items.contains(where: { $0.resource?.address == resource.address }) else { return }
        items.append(item)
    }

    func files() throws -> TransferSources {
        try TransferSources(sources: items.map {
            guard let resource = $0.resource else { throw DirectoryFailure(.stale) }
            return .reference(try SavedResource(resource))
        })
    }
}

struct ShelfDrop: NSViewRepresentable {
    let session: ShelfSession
    let localFiles: LocalDirectorySource?
    var openOnDrop = false

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.registerForDraggedTypes([FileClipboard.reference, .fileURL])
        return view
    }

    func updateNSView(_ view: Surface, context: Context) { view.target = self }

    final class Surface: NSView {
        var target: ShelfDrop?
        private var label: String? { didSet { needsDisplay = true } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard window?.attachedSheet == nil, target?.localFiles?.context != nil,
                  sender.draggingSourceOperationMask.contains(.copy) else { return [] }
            if let selection = sender.fileDrag?.shelfSelection {
                label = "暂存 · " + BrowserDrop.summary(selection.items)
            } else {
                label = "加入暂存区"
            }
            return .copy
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let label else { return }
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            path.lineWidth = 2
            path.stroke()
            guard bounds.width > 110 else { return }
            let rect = bounds.insetBy(dx: 6, dy: 4)
            NSColor.controlBackgroundColor.setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 22).fill()
            (label as NSString).draw(at: NSPoint(x: rect.minX, y: rect.minY + 3), withAttributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor
            ])
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { label = nil }
        override func draggingEnded(_ sender: NSDraggingInfo) { label = nil }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { label = nil }
            guard label != nil, let target, let localFiles = target.localFiles, window?.attachedSheet == nil else {
                return false
            }
            let session = target.session
            if target.openOnDrop { session.showsPopover = true }
            do {
                let files = try sender.fileDrag?.shelfSelection.files()
                    ?? FileClipboard.read(sender.draggingPasteboard)
                Task { await session.drop(files, using: localFiles) }
                return true
            } catch {
                session.error = "无法读取拖入的文件引用。"
                return false
            }
        }
    }
}
#endif
