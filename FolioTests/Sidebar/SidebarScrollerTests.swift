import SwiftUI
import Testing
@testable import Folio

@MainActor
struct SidebarScrollerTests {
    @Test func verticalScrollerUsesWindowAppearanceFromFirstLayout() throws {
        let frame = NSRect(x: 0, y: 0, width: 168, height: 160)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let sidebar = SidebarView(browser: BrowserState(), tree: DirectoryTree(), space: SpaceConfiguration())
        let host = NSHostingView(rootView: sidebar)
        host.frame = frame
        window.appearance = NSAppearance(named: .aqua)
        host.appearance = NSAppearance(named: .vibrantLight)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        func findScrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScrollView(in: child) { return scroll }
            }
            return nil
        }

        let scroll = try #require(findScrollView(in: host))
        let scroller = try #require(scroll.verticalScroller)
        #expect(scroll.effectiveAppearance.name == .vibrantLight)
        #expect(scroller.effectiveAppearance.name == .aqua)

        window.appearance = NSAppearance(named: .darkAqua)
        host.appearance = NSAppearance(named: .vibrantDark)
        host.layoutSubtreeIfNeeded()
        #expect(scroll.effectiveAppearance.name == .vibrantDark)
        #expect(scroller.effectiveAppearance.name == .darkAqua)
    }
}
