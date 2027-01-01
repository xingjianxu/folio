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
            @MainActor func favorite(_ item: BrowserItem?, title: String = "收藏") throws -> NSMenuItem {
                try #require(menu(item).item(withTitle: title))
            }
            let key = KeyboardShortcut("d")
            let resolver = ShortcutResolver(profile: profile)
            #expect(try tabItem().shortcut == nil)
            #expect(try favorite(nil).keyEquivalent == "")
            #expect(try favorite(note).keyEquivalentModifierMask == .command)
            #expect(try favorite(folder).keyEquivalent == "")
            let staleAdd = try menu(note)
            #expect(resolver.handle(key, in: context))
            #expect(store.entries.map(\.name) == ["Note.txt"])
            #expect(!resolver.handle(key, in: context, repeated: true))
            staleAdd.performActionForItem(at: staleAdd.indexOfItem(withTitle: "收藏"))
            #expect(store.entries.map(\.name) == ["Note.txt"])
            #expect(try favorite(note, title: "取消收藏").keyEquivalent == "d")
            let noteMenu = try menu(note)
            noteMenu.performActionForItem(at: noteMenu.indexOfItem(withTitle: "取消收藏"))
            #expect(store.entries.isEmpty)

            let rebound = KeyboardShortcut("r", modifiers: [.command, .option])
            try profile.set(.shortcuts(.init(rows: [.init(.window(.toggleFavorite), [rebound])])), for: .shortcuts)
            #expect(try favorite(note).keyEquivalent == "r")
            browser.select([])
            #expect(try tabItem().shortcut == .single(rebound))
            #expect(try favorite(nil).keyEquivalent == "r")
            #expect(try favorite(note).keyEquivalent == "")
            let customResolver = ShortcutResolver(profile: profile)
            #expect(!customResolver.handle(key, in: context))
            #expect(customResolver.handle(rebound, in: context))
            #expect(store.entries.map(\.name) == ["files"])
            #expect(try tabItem().title == "取消收藏")
            #expect(try favorite(nil, title: "取消收藏").keyEquivalent == "r")
            try tabItem().perform()
            #expect(store.entries.isEmpty)

            browser.select([folder.id])
            #expect(customResolver.handle(rebound, in: context))
            #expect(store.entries.map(\.name) == ["subfolder"])
            #expect(try favorite(folder, title: "取消收藏").keyEquivalent == "r")
            #expect(try tabItem().shortcut == nil)
            #expect(customResolver.handle(rebound, in: context))
            #expect(store.entries.isEmpty)

            let stale = try menu(folder)
            browser.select([folder.id, note.id])
            stale.performActionForItem(at: stale.indexOfItem(withTitle: "收藏"))
            #expect(store.entries.isEmpty)
            #expect(!customResolver.handle(rebound, in: context))
            #expect(try favorite(note).keyEquivalent == "")
            #expect(try favorite(nil).keyEquivalent == "")
            let mixed = try menu(note)
            mixed.performActionForItem(at: mixed.indexOfItem(withTitle: "收藏"))
            #expect(Set(store.entries.map(\.name)) == ["subfolder", "Note.txt"])

            browser.select([note.id])
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(try tabItem().shortcut == nil)
            #expect(try favorite(note, title: "取消收藏").keyEquivalent == "")
            #expect(customResolver.handle(rebound, in: context))
            #expect(store.entries.map(\.name) == ["subfolder"])
            let blank = try menu(nil)
            blank.performActionForItem(at: blank.indexOfItem(withTitle: "收藏"))
            #expect(store.entries.map(\.name) == ["subfolder", "files"])
            #expect(browser.selectedIDs == [note.id])
            #expect(store.entries.allSatisfy { $0.workspaceID == session.space.id })
            #expect(try FavoriteStore(url: root.deletingLastPathComponent().appending(path: "favorites.json")).entries == store.entries)

            browser.retryLoad()
            #expect(!customResolver.handle(rebound, in: context))
            #expect(store.entries.map(\.name) == ["subfolder", "files"])
        }
    }

    @Test func resultSelectionUsesOnlyAnAvailableSingleRow() async throws {
        let names = (0..<DirectoryWindow.selectionLimit).map { "Item-\($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, root in
            let store = try FavoriteStore(url: root.deletingLastPathComponent().appending(path: "favorites.json"))
            let session = WindowSession()
            let pane = PaneState(browser: browser)
            let layout = session.workspace.layout
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            var context = CommandContext(layout: layout, presentation: CommandPresentation())
            context.window = ShortcutWindow(session: session, favorites: FavoritePresentation(), favoriteStore: store) { _ in }
            let resolver = ShortcutResolver(profile: .init())
            let key = KeyboardShortcut("d")
            let first = try #require(browser.item(at: 0))
            let second = try #require(browser.item(at: 1))
            @MainActor func menu(_ item: BrowserItem) throws -> NSMenu {
                let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: layout,
                                                            presentation: context.presentation))
                return FileMenu(target: target, preview: nil, shortcuts: MenuShortcuts(context: context, profile: .init()),
                                favoriteDestination: context.window?.favoriteDestination).makeMenu(settings: .init())
            }

            var selection = try #require(browser.wholeResult)
            browser.selectResult(selection, focus: first.id)
            #expect(!resolver.handle(key, in: context))
            #expect(try menu(first).item(withTitle: "收藏") == nil)
            selection.excluded = Set(0..<selection.total).subtracting([0])
            browser.selectResult(selection, focus: first.id)
            #expect(resolver.handle(key, in: context))
            #expect(store.entries.map(\.name) == [first.name])
            #expect(try menu(first).item(withTitle: "取消收藏")?.keyEquivalent == "d")
            let secondMenu = try menu(second)
            let add = try #require(secondMenu.item(withTitle: "收藏"))
            #expect(add.keyEquivalent == "")
            secondMenu.performActionForItem(at: secondMenu.index(of: add))
            #expect(browser.resultSelection == selection)
            #expect(store.entries.map(\.name) == [first.name, second.name])

            selection.excluded = Set(0..<selection.total).subtracting([selection.total - 1])
            #expect(browser.item(at: selection.total - 1) == nil)
            browser.selectResult(selection, focus: nil)
            #expect(!resolver.handle(key, in: context))
            #expect(store.entries.map(\.name) == [first.name, second.name])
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
            let remove = try #require(actions.items(.favorite).first)
            #expect(remove.title == "取消收藏" && remove.shortcut == nil)
            remove.perform()
            #expect(pane.selectedTab === active && store.entries.isEmpty)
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
        let binding = ShortcutPreset.favorite
        let chord = ShortcutBinding(.reverseSort, binding.keys + [.init("k", modifiers: [])])
        let overrides = try #require(ShortcutOverrides(fields: ["added": [chord.fields], "removed": []]))
        #expect(overrides.rows.contains(chord) && !overrides.rows.contains(binding))
        #expect(ShortcutOverrides(fields: overrides.fields) == overrides)
        #expect(!ShortcutPreset.defaults.contains { $0.keyTitle == "⇧⌘D" })
    }
}
