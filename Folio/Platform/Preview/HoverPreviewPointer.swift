#if os(macOS)
import SwiftUI

/// Observe the native list without intercepting events or taking focus.
/// One tracking area per enabled list, including paged and grouped lists.
struct HoverPreviewPointer: NSViewRepresentable {
    let session: HoverPreviewSession
    let itemAtRow: (Int) -> BrowserItem?

    final class Host: NSView {
        var monitor: Any?
        var source: HoverPreviewPointer?
        private var active: (row: Int, item: BrowserItem)?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseExited(with event: NSEvent) { cancel() }
        override func mouseEntered(with event: NSEvent) { move(event) }
        override func mouseMoved(with event: NSEvent) { move(event) }

        func cancel() {
            active = nil
            source?.session.cancel()
        }

        private func move(_ event: NSEvent) {
            let location = event.locationInWindow
            let point = convert(location, from: nil)
            guard let source, let window, window.isKeyWindow, window.attachedSheet == nil,
                  NSEvent.pressedMouseButtons == 0, visibleRect.contains(point),
                  let content = window.contentView,
                  let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location),
                  let table = hit.enclosingScrollView?.documentView as? NSTableView,
                  table.containsFilePoint(location) else {
                cancel()
                return
            }
            let row = table.row(at: table.convert(location, from: nil))
            guard row >= 0, let item = source.itemAtRow(row) else { cancel(); return }
            active = (row, item)
            source.session.move(over: item, at: point)
        }

        func update(_ source: HoverPreviewPointer) {
            self.source = source
            guard let active else { return }
            let item = source.itemAtRow(active.row)
            if item?.id != active.item.id || item?.resource != active.item.resource {
                self.active = nil
                Task { @MainActor in source.session.leave(active.item) }
            }
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved
        ], owner: view))
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown
        ]) { [weak view] event in
            if let window = view?.window, window === event.window { view?.cancel() }
            return event
        }
        return view
    }

    func updateNSView(_ view: Host, context: Context) { view.update(self) }

    static func dismantleNSView(_ view: Host, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }
}
#endif
