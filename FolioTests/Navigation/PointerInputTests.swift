import AppKit
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct PointerInputTests {
    @Test func wheelOnlySwitchesTabsInsideVisibleStrip() throws {
        let frame = NSRect(x: 0, y: 0, width: 720, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let container = try #require(window.contentView)
        // The view under the cursor can be a SwiftUI overlay with no enclosing table.
        let pane = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
        pane.clipsToBounds = true
        container.addSubview(pane)
        let strip = PointerInput.Host(frame: NSRect(x: 10, y: 440, width: 340, height: 28))
        strip.clipsToBounds = false
        pane.addSubview(strip)
        strip.source = PointerInput(tabs: true) { action, _, _, _ in
            if case .switchTab = action { return true }
            return false
        }
        let raw = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                       wheel1: -1, wheel2: 0, wheel3: 0))
        let wheel = try #require(NSEvent(cgEvent: raw))
        #expect(!strip.receive(wheel, at: NSPoint(x: 120, y: 200))) // File area
        #expect(!strip.receive(wheel, at: NSPoint(x: 330, y: 450))) // Clipped by the pane
        #expect(strip.receive(wheel, at: NSPoint(x: 300, y: 450)))  // Empty strip space
    }

    @Test func doubleClickOnlyReachesTabHandlerInsideStrip() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbar = NSToolbar(identifier: "testToolbar")
        let content = try #require(window.contentView)
        let contentTop = window.contentLayoutRect.maxY
        let strip = PointerInput.Host(frame: NSRect(x: 10, y: contentTop - 28, width: 340, height: 28))
        strip.clipsToBounds = false
        content.addSubview(strip)
        strip.source = PointerInput(tabs: true) { action, _, _, _ in
            if case .doubleClick = action { return true }
            return false
        }

        func click(_ count: Int, at point: NSPoint) throws -> Bool {
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                                      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: count, pressure: 1))
            return strip.receive(event, at: point)
        }

        let toolbar = NSPoint(x: 300, y: contentTop + 8)
        let inside = NSPoint(x: 300, y: contentTop - 14)
        #expect(try !click(1, at: toolbar))
        #expect(try !click(2, at: toolbar))
        #expect(try !click(2, at: NSPoint(x: 300, y: contentTop - 40)))
        #expect(try !click(1, at: inside))
        #expect(try click(2, at: inside))
    }

    // Supply native input directly to an offscreen pane. No global input,
    // system Accessibility permission or physical five-button mouse is needed.
    @Test func nativeButtonRoutingThroughFileRowsAndTabStrip() async throws {
        let layout = PaneLayout()
        let pane = layout.left
        let origin = pane.browser
        origin.navigate(to: SampleDirectorySource.album)
        origin.select(["album-project"])
        let frame = NSRect(x: 0, y: 0, width: 720, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let closeDelegate = WindowCloseDelegate()
        window.delegate = closeDelegate
        let policy = MainWindowPolicy(defaults: nil)
        let owner = TabWindow(id: UUID(), policy: policy)
        policy.opened(owner.id)
        policy.attach(window, to: owner.id)
        let content = NSHostingView(rootView: BrowserPaneContent(pane: pane, layout: layout)
            .environment(layout)
            .environment(\.tabWindow, owner))
        let container = try #require(window.contentView)
        content.frame = container.bounds
        container.addSubview(content)
        defer { content.removeFromSuperview() }

        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }

        let settings = SettingsStore(url: nil)
        func send(_ button: Int64, at point: NSPoint) throws -> Bool {
            let raw = try #require(CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown,
                                           mouseCursorPosition: .zero, mouseButton: .center))
            raw.setIntegerValueField(.mouseEventButtonNumber, value: button)
            let event = try #require(NSEvent(cgEvent: raw))
            return descendants(content).compactMap { $0 as? PointerInput.Host }
                .contains { host in
                    host.settings = settings
                    return host.receive(event, at: point)
                }
        }

        func settle() async {
            content.layoutSubtreeIfNeeded()
            await Task.yield()
            content.layoutSubtreeIfNeeded()
        }

        await settle()
        let table = try #require(descendants(content).compactMap { $0 as? NSTableView }.first)
        let folder = try #require(origin.visibleItems.firstIndex { $0.name == "封面" })
        let rect = table.rect(ofRow: folder)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let editor = NSTextView()
        container.addSubview(editor)
        #expect(window.makeFirstResponder(editor))
        #expect(try !send(2, at: point))
        window.makeFirstResponder(nil)
        editor.removeFromSuperview()
        var mappings = PointerMappings()
        mappings[.init(panel: .active, object: .directory), .sideForward] = .reverseSort
        try settings.update([.pointerMappings: .pointerMappings(mappings)])
        #expect(try send(4, at: point))
        #expect(!origin.isAscending)
        #expect(origin.selectedIDs == ["album-project"])
        #expect(try send(4, at: point))
        #expect(origin.isAscending)
        try settings.reset(.input)
        await settle()
        #expect(try send(2, at: point))
        try #require(pane.tabs.count == 2)
        #expect(pane.browser.currentLocation == SampleDirectorySource.cover)
        await settle()
        let list = NSPoint(x: 200, y: 100)
        #expect(try send(3, at: list))
        #expect(pane.browser.currentLocation == SampleDirectorySource.album)
        #expect(pane.browser.selectedIDs == ["album-project"])
        await settle()
        #expect(try send(4, at: list))
        #expect(pane.browser.currentLocation == SampleDirectorySource.cover)
        await settle()
        let strip = try #require(descendants(content).compactMap { $0 as? PointerInput.Host }
            .first { $0.source?.tabs == true })
        let firstTab = strip.convert(NSPoint(x: 24, y: strip.bounds.midY), to: nil)
        let first = pane.tabs[0].id
        pane.togglePin(first)
        await settle()
        #expect(try !send(2, at: firstTab))
        #expect(pane.tabs.count == 2)
        pane.togglePin(first)
        await settle()
        // Unpinning moves the original tab to the end. Close the active first tab.
        #expect(try send(2, at: firstTab))
        #expect(pane.tabs.count == 1)
        #expect(pane.browser === origin)
        #expect(origin.selectedIDs == ["album-project"])
        #expect(closeDelegate.requests == 0)
        await settle()
        #expect(try send(2, at: firstTab))
        #expect(closeDelegate.requests == 1)
        #expect(pane.tabs.count == 1 && pane.closedTabs.count == 1)
    }

    private final class WindowCloseDelegate: NSObject, NSWindowDelegate {
        private(set) var requests = 0

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            requests += 1
            return false
        }
    }
}
