import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ContextMenuSurfaceTests {
    private func shortcuts(_ session: WindowSession, profile: SettingsProfile = .init()) throws -> MenuShortcuts {
        var context = CommandContext(layout: session.workspace.layout, presentation: CommandPresentation())
        context.window = ShortcutWindow(session: session, favorites: FavoritePresentation(), present: { _ in })
        return try #require(MenuShortcuts(context: context, profile: profile))
    }

    @Test func closeHintFollowsTheActiveWindowPaneAndTab() throws {
        let session = WindowSession()
        let layout = session.workspace.layout
        let pane = layout.activePane
        let first = pane.selectedTab
        let second = pane.addTab()
        let strip = TabStrip(list: pane, layout: session.workspace.layout, title: { _ in "" }, identifier: "test") { _ in EmptyView() }
        func close(_ item: LocationTab, in owner: WindowSession) throws -> ContextMenuButtons.Item {
            let menu = strip.actions(for: item, shortcuts: try shortcuts(owner))
            return try #require(menu.items(.close).first)
        }
        #expect(try close(first, in: session).shortcut == nil)
        #expect(try close(second, in: session).shortcut == .single(KeyboardShortcut("w")))
        #expect(try close(second, in: WindowSession()).shortcut == nil)
        var profile = SettingsProfile()
        let key = KeyboardShortcut("j", modifiers: [.option, .command])
        try profile.set(.shortcuts(.init(rows: [.init(.window(.closeTab), [key])])), for: .shortcuts)
        let remapped = try shortcuts(session, profile: profile)
        #expect(strip.actions(for: second, shortcuts: remapped).items(.close).first?.shortcut == .single(key))
        try profile.set(.flag(false), for: .menuShortcuts)
        let hidden = MenuShortcuts(context: remapped.context, profile: profile)
        #expect(strip.actions(for: second, shortcuts: hidden).items(.close).first?.shortcut == nil)
        let otherPane = try #require(layout.split(pane, along: .horizontal))
        #expect(try close(second, in: session).shortcut == nil)
        layout.activate(pane)
        pane.togglePin(second.id)
        #expect(try close(second, in: session).shortcut == nil)
        pane.selectTab(first.id)
        #expect(try close(first, in: session).shortcut == .single(KeyboardShortcut("w")))
        pane.closeTab(first.id)
        let splitClose = try close(second, in: session)
        #expect(!splitClose.enabled && splitClose.shortcut == nil)
        pane.togglePin(second.id)
        #expect(try !close(second, in: session).enabled)
        layout.close(otherPane)
        let lastClose = try close(second, in: session)
        #expect(lastClose.enabled && lastClose.shortcut == .single(KeyboardShortcut("w")))
        let rebound = strip.actions(for: second, shortcuts: remapped).items(.close).first
        #expect(rebound?.shortcut == .single(key))
        #expect(strip.actions(for: second, shortcuts: hidden).items(.close).first?.shortcut == nil)
    }

    @Test func tabGroupShortcutUsesOnlyAnExplicitMatchingTarget() throws {
        let session = WindowSession()
        let pane = session.workspace.activePane
        let first = pane.selectedTab
        pane.createGroup(named: "A", for: first.id)
        let group = try #require(first.group)
        let second = pane.addTab()
        let strip = TabStrip(list: pane, layout: session.workspace.layout, title: { _ in "" }, identifier: "test") { _ in EmptyView() }
        let key = KeyboardShortcut("j", modifiers: [.option, .command])
        let chord = ShortcutBinding(.window(.group, group.id.uuidString), [key, .init("r", modifiers: [])])
        let store = SettingsStore(url: nil)
        try store.update([.shortcuts: .shortcuts(.init(rows: [
            .init(.window(.closeTab), [.init("w")]), .init(.window(.group), [.init("g")]), chord
        ]))])
        let bindings = try shortcuts(session, profile: store.active)
        let menu = strip.actions(for: second, shortcuts: bindings)
        #expect(menu.items(.close).first?.shortcut == .single(KeyboardShortcut("w")))
        #expect(menu.items(.moveToGroup).first?.shortcut == .sequence(chord.keyTitle))
        #expect(strip.actions(for: first, shortcuts: bindings).items(.moveToGroup).first?.shortcut == nil)
        pane.setGroup(group, for: second.id)
        #expect(menu.items(.moveToGroup).first?.shortcut == nil)
    }

    @Test func onlyTheImmediateBreadcrumbParentOffersCommandUp() throws {
        let session = WindowSession()
        let browser = session.workspace.browser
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
