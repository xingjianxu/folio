#if os(macOS)
import SwiftUI

extension TabDrag {
    static let pasteboardType = NSPasteboard.PasteboardType(locationType.identifier)

    static func location(on pasteboard: NSPasteboard) -> TabDrag? {
        guard pasteboard.pasteboardItems?.count == 1,
              let data = pasteboard.data(forType: pasteboardType) else { return nil }
        return try? JSONDecoder().decode(TabDrag.self, from: data)
    }
}

struct TabDockDrop: NSViewRepresentable {
    let layout: PaneLayout
    let leaf: UUID
    @Environment(\.tabWindow) private var window

    func makeNSView(context: Context) -> DockView {
        let view = DockView()
        view.registerForDraggedTypes([TabDrag.pasteboardType])
        return view
    }

    func updateNSView(_ view: DockView, context: Context) {
        view.leaf = leaf
        view.source = { drag in
            guard let window else { return nil }
            return window.policy.dockingSource(for: drag, in: window.id, layout: layout)
        }
        view.commit = { id, source, edge in
            layout.dock(id, from: source, at: edge, of: leaf)
        }
    }

    final class DockView: NSView {
        var leaf: UUID? {
            didSet { if leaf != oldValue { clear() } }
        }
        var source: ((TabDrag) -> PaneState?)?
        var commit: ((UUID, PaneState, PaneEdge) -> Bool)?
        private var drag: TabDrag?
        private var edge: PaneEdge?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            clear()
            guard sender.draggingSource != nil,
                  let payload = TabDrag.location(on: sender.draggingPasteboard),
                  source?(payload) != nil else { return [] }
            drag = payload
            needsDisplay = true
            return draggingUpdated(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard drag != nil else { return [] }
            let next = PaneEdge.nearest(to: convert(sender.draggingLocation, from: nil), in: bounds)
            if edge != next {
                edge = next
                needsDisplay = true
            }
            return next == nil ? [] : .move
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { clear() }
            guard let drag, let pane = source?(drag),
                  let edge = PaneEdge.nearest(to: convert(sender.draggingLocation, from: nil), in: bounds)
            else { return false }
            guard commit?(drag.id, pane, edge) == true else { return false }
            if let window, !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            return true
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { clear() }
        override func draggingEnded(_ sender: NSDraggingInfo) { clear() }

        private func clear() {
            drag = nil
            edge = nil
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard drag != nil else { return }
            let tint = NSColor.controlAccentColor
            let area = bounds.insetBy(dx: 5, dy: 5)
            let outline = NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8)
            tint.withAlphaComponent(0.6).setStroke()
            outline.lineWidth = 2
            outline.setLineDash([6, 4], count: 2, phase: 0)
            outline.stroke()
            guard let edge else { return }
            let side: CGRectEdge = switch edge {
            case .left: .minXEdge
            case .right: .maxXEdge
            case .top: .minYEdge
            case .bottom: .maxYEdge
            }
            let half = area.divided(atDistance: edge.axis.length(of: area.size) / 2, from: side).slice
            let preview = NSBezierPath(roundedRect: half, xRadius: 8, yRadius: 8)
            tint.withAlphaComponent(0.2).setFill()
            preview.fill()
            tint.setStroke()
            preview.lineWidth = 2
            preview.stroke()
        }
    }
}
#endif
