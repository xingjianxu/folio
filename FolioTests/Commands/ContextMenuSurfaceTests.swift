import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ContextMenuSurfaceTests {
    private func shortcuts(_ session: WindowSession, profile: SettingsProfile = .init()) throws -> MenuShortcuts {
        var context = CommandContext(layout: session.workspace.selectedTab.layout, presentation: CommandPresentation())
        context.window = ShortcutWindow(session: session, favorites: FavoritePresentation(), present: { _ in })
        return try #require(MenuShortcuts(context: context, profile: profile))
    }

    @Test func closeHintFollowsTheActiveWindowPaneAndTab() throws {
        let session = WindowSession()
        let layout = session.workspace.selectedTab.layout
        let pane = layout.activePane
        let first = pane.selectedTab
        let second = pane.addTab()
        let strip = TabStrip(list: pane, title: { _ in "" }, identifier: "test") { _ in EmptyView() }
        func close(_ item: LocationTab, in owner: WindowSession) throws -> MenuShortcut? {
            let menu = strip.actions(for: item, shortcuts: try shortcuts(owner))
            return try #require(menu.items(.close).first).shortcut
        }
        #expect(try close(first, in: session) == nil)
        #expect(try close(second, in: session) == .single(KeyboardShortcut("w")))
        #expect(try close(second, in: WindowSession()) == nil)
        layout.split(pane, along: .horizontal)
        #expect(try close(second, in: session) == nil)
        layout.activate(pane)
        pane.togglePin(second.id)
        #expect(try close(second, in: session) == nil)
        pane.selectTab(first.id)
        #expect(try close(first, in: session) == .single(KeyboardShortcut("w")))
        #expect(pane.tabs.count == 2)
    }

    @Test func taskGroupShortcutUsesOnlyAnExplicitMatchingTarget() throws {
        let session = WindowSession()
        let workspace = session.workspace
        let first = workspace.selectedTab
        workspace.createGroup(named: "A", for: first.id)
        let group = try #require(first.group)
        let second = workspace.addTab()
        let strip = TabStrip(list: workspace, title: { _ in "" }, identifier: "test") { _ in EmptyView() }
        let key = KeyboardShortcut("j", modifiers: [.option, .command])
        let chord = ShortcutBinding(.window(.taskGroup, group.id.uuidString), [key, .init("r", modifiers: [])])
        let store = SettingsStore(url: nil)
        try store.update([.shortcuts: .shortcuts(.init(rows: [
            .init(.window(.closeTab), [.init("w")]), .init(.window(.taskGroup), [.init("g")]), chord
        ]))])
        let bindings = try shortcuts(session, profile: store.active)
        let menu = strip.actions(for: second, shortcuts: bindings)
        #expect(menu.items(.close).first?.shortcut == nil)
        #expect(menu.items(.moveToGroup).first?.shortcut == .sequence(chord.keyTitle))
        #expect(strip.actions(for: first, shortcuts: bindings).items(.moveToGroup).first?.shortcut == nil)
        workspace.setGroup(group, for: second.id)
        #expect(menu.items(.moveToGroup).first?.shortcut == nil)
    }

    @Test func onlyTheImmediateBreadcrumbParentOffersCommandUp() throws {
        let session = WindowSession()
        let browser = session.workspace.selectedTab.browser
        let destination = SampleDirectorySource.cover
        try #require(browser.navigate(to: destination))
        let path = BreadcrumbPath(location: destination)
        let bar = BreadcrumbBar(browser: browser, edit: .constant(nil))
        let bindings = try shortcuts(session)
        let hints = path.components.map {
            bar.menu(for: $0, path: path, shortcuts: bindings).items(.navigate).first?.shortcut
        }
        #expect(hints == [nil, .single(KeyboardShortcut(.upArrow, modifiers: .command)), nil])
        #expect(browser.currentLocation == destination)
    }

    @Test func sidebarUnpinRequiresOneMatchingOriginAndSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let file = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let other = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.select([file.id])
            let action = try #require(ItemPinAction(in: browser))
            action.perform(in: browser)
            let pins = browser.pinStore.sidebarPins(for: file.resource?.id.source)
            let pin = try #require(pins.first { $0.matchesUnpin(in: browser) })
            #expect(pin.matchesUnpin(in: browser))
            let extra = SidebarPin(name: pin.name, resource: pin.resource, origin: .collection("album", "member"))
            let merged = try #require(SidebarPin.merged([pin, extra]).first)
            #expect(!merged.matchesUnpin(in: browser))
            browser.select([file.id, other.id])
            #expect(!pin.matchesUnpin(in: browser))
            #expect(browser.isPinned(file.id))
        }
    }
}
