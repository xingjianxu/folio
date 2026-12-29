import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ItemPinTests {
    @Test func legacyOrderIsIgnoredAndOnlyPinsSurviveSaving() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, folder in
            let scope = try #require(browser.pinScope)
            let url = try #require(browser.pinStore.fileURL)
            let first = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let last = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            let entries: [String: Any] = [
                first.id: ["isPinned": false, "manualOrder": 1],
                last.id: ["isPinned": true, "manualOrder": 0, "pin": ["name": last.name]]
            ]
            let legacy: [String: Any] = ["mode": "manual", "entries": entries]
            try JSONSerialization.data(withJSONObject: ["version": 1, "scopes": [scope.storageKey: legacy]]).write(to: url)
            let context = FolioContext(dataDirectory: url.deletingLastPathComponent(), initialDirectory: folder)
            let reopened = BrowserState(client: LocalDirectorySource(context: context))
            await reopened.loadPending()
            #expect(reopened.sortedItems.map(\.id) == browser.sortedItems.map(\.id))
            #expect(reopened.isPinned(last.id) && !reopened.isPinned(first.id))
            #expect(!BrowserCommand.sortBy(.manual).isAvailable(in: CommandContext(browser: reopened)))
            reopened.select([first.id])
            BrowserCommand.toggleItemPin.perform(in: CommandContext(browser: reopened))
            let pins = DirectoryPinStore(fileURL: url).snapshot(for: scope)
            #expect(Set(pins.entries.keys) == [last.id, first.id])
            #expect(pins.entries[last.id]?.pin?.name == last.name)
            #expect(try !String(contentsOf: url, encoding: .utf8).contains("manualOrder"))
        }
    }

    @Test func savedDirectorySortKeepsAutomaticKeysAndFallsBackToName() throws {
        let browser = BrowserState(items: [
            .init(id: "a", name: "Photo 10", kind: .file, byteCount: 10),
            .init(id: "b", name: "Photo 2", kind: .file, byteCount: 2)
        ])
        let source = try #require(browser.viewSource)
        let size = SortKeySpec.desc(.size)
        var view = browser.viewConfiguration
        view.sort.keys = [.asc(.manual), size]
        #expect(browser.applyViewConfiguration(view, for: source))
        #expect(browser.sortSpec.keys == [size])
        #expect(browser.sortedItems.map(\.id) == ["a", "b"])
        view.sort.keys = [.desc(.manual)]
        #expect(browser.applyViewConfiguration(view, for: source))
        browser.addSortKey(.manual)
        #expect(browser.sortSpec.isDefault)
        #expect(browser.sortedItems.map(\.id) == ["b", "a"])
    }

    @Test func shortcutRespectsSelectionFocusAndMixedPins() throws {
        let browser = BrowserState(items: [
            .init(id: "one", name: "One", kind: .file),
            .init(id: "two", name: "Two", kind: .directory)
        ])
        var context = CommandContext(browser: browser)
        let resolver = ShortcutResolver(profile: SettingsProfile())
        let key = KeyboardShortcut("p", modifiers: [.option, .command])
        #expect(!resolver.handle(key, in: context))
        browser.selectionMode = .professional
        browser.select(["one"], focus: "two")
        for focus in [BrowserCommandFocus.text, .terminal, .shelf] {
            context.focus = focus
            #expect(!resolver.handle(key, in: context))
        }
        context.focus = .browser
        #expect(!resolver.handle(key, in: context, composing: true))
        #expect(resolver.handle(key, in: context))
        #expect(browser.isPinned("one") && !browser.isPinned("two"))
        browser.select(["one", "two"])
        #expect(resolver.handle(key, in: context))
        #expect(browser.isPinned("one") && browser.isPinned("two"))
        #expect(resolver.handle(key, in: context))
        #expect(!browser.isPinned("one") && !browser.isPinned("two"))
    }

    @Test func rejectsDescendantsFlatAndRecentResults() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, folder in
            let local = try #require(browser.localFiles?.context)
            let command = BrowserCommand.toggleItemPin
            let context = CommandContext(browser: browser)
            let parent = try #require(browser.visibleItems.first { $0.name == "subfolder" })
            try Data().write(to: folder.appending(path: "subfolder/Child.txt"))
            browser.setExpanded(true, item: parent)
            await browser.outline.branches[parent.id]?.reader?.value
            await browser.outline.update?.value
            let child = try #require(browser.visibleItems.first { $0.name == "Child.txt" })
            browser.select([parent.id, child.id])
            #expect(!command.isAvailable(in: context))
            browser.setExpanded(false, item: parent)
            browser.showFlat(FlatOptions())
            await browser.loadPending()
            browser.select([try #require(browser.visibleItems.first).id])
            #expect(!command.isAvailable(in: context))
            let recent = RecentFile(url: folder.appending(path: "A.txt"), opened: .now)
            local.recentFiles = RecentFiles { SpotlightRecentFiles.Results { $0.yield([recent]) } }
            browser.navigate(to: .recentFiles(source: local.source))
            await browser.loadPending()
            browser.select([try #require(browser.visibleItems.first).id])
            #expect(browser.showsRecentFiles && !command.isAvailable(in: context))
        }
    }
}
