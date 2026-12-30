#if os(macOS)
import SwiftUI

/// Keep the system window buttons, but size the content independently of NSToolbar.
struct BrowserTitleBar<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: () -> Content

    final class Host: NSHostingView<Content> {
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .toolbar }
        override var mouseDownCanMoveWindow: Bool { true }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host(rootView: content())
        view.sizingOptions = []
        view.safeAreaRegions = []
        return view
    }

    func updateNSView(_ view: Host, context: Context) { view.rootView = content() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 720, height: 34)
    }
}
#endif
