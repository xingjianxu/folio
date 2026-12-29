#if os(macOS)
import SwiftUI

/// A tool belongs to the selected task, never a separate browser scene.
struct FloatingToolHost: View {
    @Environment(ShelfSession.self) private var shelf: ShelfSession?
    let layout: PaneLayout
    let jobs: JobMonitor

    var body: some View {
        ForEach(layout.floatingTools) { tool in
            PanelAnchor(tool: tool, layout: layout, jobs: jobs, shelf: shelf)
                .id(ObjectIdentifier(tool))
                .frame(width: 0, height: 0)
        }
    }

    static func initialFrame(beside owner: CGRect, screen: CGRect, index: Int) -> CGRect {
        let offset = CGFloat(index) * 24
        let width: CGFloat = 390
        let onLeft = screen.maxX - owner.maxX < width + 8 && owner.minX - screen.minX >= width + 8
        let x = onLeft ? owner.minX - 8 - width + offset : owner.maxX + 8 - offset
        return CGRect(x: x, y: owner.maxY - 320 - offset, width: width, height: 320)
    }

    /// Keep the whole panel (including its title bar) on the screen with
    /// the largest overlap. Prefer the owner's screen if that display left.
    static func visibleFrame(_ frame: CGRect, screens: [CGRect], fallback: CGRect) -> CGRect {
        let screen = screens.max { a, b in
            let lhs = a.intersection(frame)
            let rhs = b.intersection(frame)
            return lhs.width * lhs.height < rhs.width * rhs.height
        }
        let area = screen.flatMap { $0.intersects(frame) ? $0 : nil } ?? fallback
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        return CGRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                      y: min(max(frame.minY, area.minY), area.maxY - height),
                      width: width, height: height)
    }
}

private struct PanelAnchor: NSViewRepresentable {
    let tool: ToolPane
    let layout: PaneLayout
    let jobs: JobMonitor

    let shelf: ShelfSession?

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.owner = self
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {}

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.dismiss()
        view.owner = nil
    }

    final class Anchor: NSView, NSWindowDelegate {
        var owner: PanelAnchor?
        private var panel: NSPanel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            dismiss()
            guard let owner, let window else { return }
            let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                backing: .buffered, defer: true)
            panel.isReleasedWhenClosed = false
            panel.isRestorable = false
            panel.collectionBehavior = .fullScreenAuxiliary
            panel.title = switch owner.tool.content {
            case .preview: "预览"
            case .inspector: "检查器"
            case .shelf: "暂存区"
            case .jobs: "后台任务"
            case .terminal: "终端"
            }
            panel.contentView = NSHostingView(rootView: ToolPaneView(tool: owner.tool, layout: owner.layout)
                .environment(owner.layout)
                .environment(owner.shelf)
                .environment(owner.jobs))
            panel.contentMinSize = NSSize(width: 260, height: 160)
            let initial = owner.tool.floatingFrame ?? FloatingToolHost.initialFrame(
                beside: window.frame, screen: window.screen?.visibleFrame ?? window.frame,
                index: window.childWindows?.count ?? 0
            )
            panel.setFrame(initial, display: false)
            self.panel = panel
            fitToScreen()
            owner.tool.floatingFrame = panel.frame
            panel.delegate = self
            window.addChildWindow(panel, ordered: .above)
            NotificationCenter.default.addObserver(self, selector: #selector(fitToScreen),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }

        @objc private func fitToScreen() {
            guard let panel, let screen = window?.screen ?? NSScreen.main else { return }
            panel.setFrame(FloatingToolHost.visibleFrame(panel.frame, screens: NSScreen.screens.map(\.visibleFrame),
                                                        fallback: screen.visibleFrame), display: true)
        }

        // The title-bar close button returns the tool to the layout. Switching
        // tasks removes the native view only and preserves the floating state.
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if let owner { owner.layout.setFloating(false, for: owner.tool) }
            return false
        }

        func windowDidMove(_ notification: Notification) { owner?.tool.floatingFrame = panel?.frame }
        func windowDidResize(_ notification: Notification) { owner?.tool.floatingFrame = panel?.frame }

        func dismiss() {
            guard let panel else { return }
            NotificationCenter.default.removeObserver(self)
            panel.delegate = nil
            panel.parent?.removeChildWindow(panel)
            panel.close()
            self.panel = nil
        }
    }
}
#endif
