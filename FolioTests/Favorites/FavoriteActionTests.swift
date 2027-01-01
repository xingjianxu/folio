import SwiftUI
import Testing
@testable import Folio

@MainActor
struct FavoriteActionTests {
    @Test func tabAndListHintsRespectTargetRebindingAndVisibility() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Note.txt"]) { browser, root in
            let store = try FavoriteStore(url: root.deletingLastPathComponent().appending(path: "favorites.json"))
            let session = WindowSession(space: SpaceConfiguration(favoriteScope: .space))
            let pane = PaneState(browser: browser)
            let layout = session.workspace.layout
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            var context = CommandContext(layout: layout, presentation: CommandPresentation())
            context.window = ShortcutWindow(session: session, favorites: FavoritePresentation(), favoriteStore: store) { _ in }
            let destination = try #require(context.window?.favoriteDestination)
            let strip = TabStrip(list: pane, layout: layout, title: { _ in "" }, identifier: "test") { _ in EmptyView() }
            let tab = pane.selectedTab
            let note = try #require(browser.visibleItems.first { $0.name == "Note.txt" })
            let folder = try #require(browser.visibleItems.first { $0.name == "subfolder" })
            browser.select([note.id])
            var profile = SettingsProfile()
            @MainActor func hints() -> MenuShortcuts? { MenuShortcuts(context: context, profile: profile) }
            @MainActor func tabItem() throws -> ContextMenuButtons.Item {
                let menu = strip.actions(for: tab, destination: destination, shortcuts: hints())
                return try #require(menu.items(.favorite).first)
            }
            @MainActor func menu(_ item: BrowserItem?) throws -> NSMenu {
                let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: layout,
                                                            presentation: context.presentation))
                return FileMenu(target: target, preview: nil, shortcuts: hints(),
                                favoriteDestination: destination).makeMenu(settings: .init())
            }
            @MainActor func favorite(_ item: BrowserItem?) throws -> NSMenuItem {
                try #require(menu(item).item(withTitle: "收藏"))
            }
            #expect(try tabItem().shortcut == .single(KeyboardShortcut("d")))
            #expect(try favorite(nil).keyEquivalentModifierMask == .command)
            #expect(try favorite(note).keyEquivalentModifierMask == [.command, .shift])
            #expect(try favorite(folder).keyEquivalent == "")
            let current = KeyboardShortcut("j")
            let selection = KeyboardShortcut("r", modifiers: [.command, .option])
            try profile.set(.shortcuts(.init(rows: [
                .init(.window(.favoriteDirectory), [current]), .init(.window(.favoriteSelection), [selection])
            ])), for: .shortcuts)
            #expect(try tabItem().shortcut == .single(current))
            #expect(try favorite(nil).keyEquivalent == "j")
            #expect(try favorite(note).keyEquivalent == "r")
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(try tabItem().shortcut == nil)
            #expect(try favorite(note).keyEquivalent == "")
            #expect(try favorite(nil).keyEquivalent == "")
            let stale = try menu(folder)
            browser.select([folder.id, note.id])
            stale.performActionForItem(at: stale.indexOfItem(withTitle: "收藏"))
            #expect(store.entries.isEmpty)
            let mixed = try menu(note)
            mixed.performActionForItem(at: mixed.indexOfItem(withTitle: "收藏"))
            #expect(Set(store.entries.map(\.name)) == ["subfolder", "Note.txt"])
            let resolver = ShortcutResolver(profile: profile)
            #expect(resolver.handle(selection, in: context))
            #expect(store.entries.count == 2)
            let blank = try menu(nil)
            blank.performActionForItem(at: blank.indexOfItem(withTitle: "收藏"))
            #expect(store.entries.last?.name == "files")
            #expect(resolver.handle(current, in: context))
            #expect(store.entries.count == 3)
            #expect(store.entries.allSatisfy { $0.workspaceID == session.space.id })
            #expect(store.rows(space: session.space).map(\.entry) == store.entries)
            #expect(try FavoriteStore(url: root.deletingLastPathComponent().appending(path: "favorites.json")).entries == store.entries)
            browser.select([])
            #expect(!resolver.handle(selection, in: context))
        }
    }

    @Test func restoredBackgroundTabSavesItsOwnDirectoryWithoutActivation() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let store = try FavoriteStore(url: root.deletingLastPathComponent().appending(path: "favorites.json"))
            let session = WindowSession()
            let pane = PaneState(browser: browser)
            let layout = session.workspace.layout
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let active = pane.selectedTab
            let other = pane.addTab()
            other.browser.restore(try #require(browser.savedBrowser))
            pane.selectTab(active.id)
            var context = CommandContext(layout: layout, presentation: CommandPresentation())
            context.window = ShortcutWindow(session: session, favorites: FavoritePresentation(), favoriteStore: store) { _ in }
            let strip = TabStrip(list: pane, layout: layout, title: { _ in "" }, identifier: "test") { _ in EmptyView() }
            let actions = strip.actions(for: other, destination: context.window?.favoriteDestination,
                                        shortcuts: MenuShortcuts(context: context, profile: .init()))
            let item = try #require(actions.items(.favorite).first)
            #expect(item.shortcut == nil)
            item.perform()
            #expect(pane.selectedTab === active)
            #expect(store.entries.first?.target.location == browser.currentLocation)
            #expect(store.entries.first?.workspaceID == nil)
        }
    }

    @Test func fileFavoriteRejectsReplacementAndCanBeRetried() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Note.txt"]) { browser, root in
            let store = try FavoriteStore(url: root.deletingLastPathComponent().appending(path: "favorites.json"))
            let space = SpaceConfiguration()
            let note = try #require(browser.visibleItems.first { $0.name == "Note.txt" })
            let items = try #require(FavoriteResource.selection(in: browser, items: [note]))
            try store.add(items, in: space)
            let entry = try #require(store.entries.first)
            let navigation = FavoriteNavigation(entry: entry, space: space, store: store, presentation: FavoritePresentation())
            let url = root.appending(path: "Note.txt")
            let moved = root.appending(path: "Original.txt")
            try FileManager.default.moveItem(at: url, to: moved)
            try Data().write(to: url)
            browser.select([])
            await navigation.revealFile(in: browser)
            #expect(browser.selectedIDs.isEmpty && store.entries.first?.isUnavailable == true)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: moved, to: url)
            await navigation.revealFile(in: browser)
            #expect(browser.selectedIDs == [note.id] && store.entries.first?.isUnavailable == false)
        }
    }

    @Test func olderMenuLayoutsAndShortcutPrefixesSurviveFavorites() throws {
        var settings = ContextMenuSettings()
        for scope in MenuScope.allCases where scope.actions.contains(.favorite) {
            settings[scope].rows.removeAll { $0.action == .favorite }
            settings[scope].rows.reverse()
            settings[scope].rows[0].display = .hidden
        }
        let restored = try #require(ContextMenuSettings(fields: settings.fields))
        for scope in MenuScope.allCases where scope.actions.contains(.favorite) {
            #expect(restored[scope].rows.filter { $0.action != .favorite } == settings[scope].rows)
            #expect(restored[scope].rows.filter { $0.action == .favorite }.count == 1)
        }
        for binding in ShortcutPreset.favorites {
            let chord = ShortcutBinding(.reverseSort, binding.keys + [.init("k", modifiers: [])])
            let overrides = try #require(ShortcutOverrides(fields: ["added": [chord.fields], "removed": []]))
            #expect(overrides.rows.contains(chord) && !overrides.rows.contains(binding))
            #expect(ShortcutOverrides(fields: overrides.fields) == overrides)
        }
    }
}
