#if os(macOS)
import AppKit
import SwiftUI

/// Uses the ordinary file drag payload. A drop only persists references.
struct CollectionDrop: NSViewRepresentable {
    let navigator: CollectionNavigator
    let browser: BrowserState
    let collectionID: String

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.registerForDraggedTypes([FileClipboard.reference, .fileURL])
        return view
    }

    func updateNSView(_ view: Surface, context: Context) { view.target = self }

    final class Surface: NSView {
        var target: CollectionDrop?
        private var accepting = false {
            didSet { needsDisplay = true }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            accepting = window?.attachedSheet == nil && target?.browser.localFiles?.context != nil
                && sender.draggingSourceOperationMask.contains(.copy)
            return accepting ? .copy : []
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { accepting = false }
        override func draggingEnded(_ sender: NSDraggingInfo) { accepting = false }

        override func draw(_ dirtyRect: NSRect) {
            if accepting {
                NSColor.controlAccentColor.setStroke()
                let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
                path.lineWidth = 2
                path.stroke()
            }
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { accepting = false }
            guard accepting, let target, let localFiles = target.browser.localFiles,
                  window?.attachedSheet == nil else { return false }
            let source = localFiles.context.source
            do {
                let files = try sender.fileDrag?.shelfSelection.files()
                    ?? FileClipboard.read(sender.draggingPasteboard)
                Task {
                    do {
                        let resolved = try await files.resolve(in: source, page: localFiles.page(for:))
                        let references = try resolved.items.map { item in
                            guard let resource = item.resource else { throw DirectoryFailure(.stale) }
                            return try SavedResource(resource)
                        }
                        await target.navigator.add(references, to: target.collectionID, in: target.browser)
                    } catch {
                        target.navigator.error = error.localizedDescription
                    }
                }
                return true
            } catch {
                target.navigator.error = "无法读取拖入的文件引用。"
                return false
            }
        }
    }
}
#endif
