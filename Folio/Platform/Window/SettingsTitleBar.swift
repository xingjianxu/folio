#if os(macOS)
import SwiftUI

struct SettingsTitleBar: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {}

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Settings uses a separate preferences toolbar below the title bar by default.
            window?.toolbarStyle = .unified
        }
    }
}
#endif
