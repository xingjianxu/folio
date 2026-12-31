import Foundation
import Testing
@testable import Folio

@MainActor
struct ClosedTabTests {
    @Test func restoresBackgroundPageAndBothDirectionsWithIndependentPositions() {
        let pane = PaneState()
        let first = pane.selectedTab
        let middle = pane.addTab()
        let browser = middle.browser
        browser.select(["report"])
        browser.scrollAnchor = "photo-2"
        browser.navigate(to: SampleDirectorySource.album)
        browser.navigate(to: SampleDirectorySource.cover)
        #expect(browser.goBack())
        browser.viewKind = .grid
        browser.rowZoom = 2
        browser.setPrimarySort(.size, direction: .desc)
        browser.addSortKey(.name(), direction: .asc)
        browser.setSingleGroup(.extension(caseSensitive: false))
        let collapsed = GroupPath(segments: [.text("jpg")])
        browser.toggleGroupCollapsed(collapsed)
        browser.toggleHiddenItems()
        browser.select(["travel-photo"])
        browser.scrollAnchor = "travel-photo"
        browser.filterOptions = BrowserFilterOptions(syntax: .regex, caseSensitive: true)
        browser.updateFilter("Project")
        browser.visibleScrollAnchor = "album-project"
        browser.select(["album-project"])
        let view = browser.viewConfiguration
        let last = pane.addTab()
        pane.closeTab(middle.id)
        #expect(pane.selectedTab === last)
        browser.updateFilter("")
        pane.selectionMode = .checkbox
        pane.reopenClosedTab()
        let restored = pane.browser
        #expect(pane.tabs.map(\.id) == [first.id, pane.selectedTab.id, last.id])
        #expect(pane.selectedTab.id != middle.id && restored !== browser)
        #expect(restored.currentLocation == SampleDirectorySource.album)
        #expect(restored.viewConfiguration == view)
        #expect(restored.collapsedGroupPaths == [collapsed])
        #expect(restored.rowZoom == 2 && restored.selectionMode == .checkbox)
        #expect(restored.selectedIDs == ["album-project"])
        #expect(restored.focusedID == "album-project")
        #expect(restored.visibleScrollAnchor == "album-project")
        restored.updateFilter("")
        #expect(restored.visibleScrollAnchor == "travel-photo")
        #expect(restored.selectedIDs == ["travel-photo"])
        #expect(restored.goForward())
        #expect(restored.currentLocation == SampleDirectorySource.cover)
        #expect(restored.goBack())
        #expect(restored.goBack())
        #expect(restored.currentLocation == SampleDirectorySource.root)
        #expect(restored.selectedIDs == ["report"])
        #expect(restored.scrollAnchor == "photo-2")
        #expect(!pane.canReopenClosedTab)
    }

    @Test func keepsOnlyTwentyExplicitClosesInReverseOrder() {
        let pane = PaneState()
        let first = pane.selectedTab
        pane.closeTab(first.id)
        let moved = pane.addTab()
        #expect(pane.transferTab(moved.id, to: PaneState(), before: nil))
        pane.closeTab(moved.id)
        #expect(!pane.canReopenClosedTab)
        for index in 0...20 {
            let tab = pane.addTab()
            tab.browser.updateFilter(String(index))
            pane.closeTab(tab.id)
        }
        for index in (1...20).reversed() {
            pane.reopenClosedTab()
            #expect(pane.browser.filterQuery == String(index))
        }
        #expect(!pane.canReopenClosedTab)
        pane.reopenClosedTab()
        #expect(pane.tabs.count == 21 && pane.tabs.first === first)
    }

    @Test func reopensExternalDirectoryClosedBeforeFirstRead() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let pane = PaneState(browser: browser)
            let folder = root.appending(path: "subfolder")
            let expected = try #require(browser.currentLocation?.replacingPath(LocalFiles.path(of: folder)))
            pane.openExternalDirectory(folder)
            let pending = pane.selectedTab
            try #require(pending.browser.directory == nil && pending.browser.requestedLocation == expected)
            pane.closeTab(pending.id)
            pane.reopenClosedTab()
            #expect(pane.browser.requestedLocation == expected)
            await pane.browser.loadPending()
            #expect(pane.browser.currentLocation == expected)
            #expect(!pane.canReopenClosedTab)
        }
    }

    @Test func freshReadRejectsReplacedItemsAndDirectories() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["a.txt", "b.txt"]) { browser, folder in
            let pane = PaneState(browser: browser)
            let tab = pane.selectedTab
            let a = try #require(browser.visibleItems.first { $0.name == "a.txt" })
            let b = try #require(browser.visibleItems.first { $0.name == "b.txt" })
            browser.toggleQuickFind()
            browser.updateFilter("txt")
            await browser.loadPending()
            browser.select([a.id, b.id], focus: b.id)
            browser.viewKind = .grid
            browser.isOpening = true
            pane.addTab()
            pane.closeTab(tab.id)
            let manager = FileManager.default
            let path = folder.appending(path: "a.txt")
            try manager.moveItem(at: path, to: folder.deletingLastPathComponent().appending(path: "old.txt"))
            try Data().write(to: path)
            pane.reopenClosedTab()
            pane.closeTab(pane.selectedTab.id)
            pane.reopenClosedTab()
            let reopened = pane.browser
            #expect(reopened.directory == nil && reopened.selectedIDs.isEmpty && !reopened.isOpening)
            await reopened.loadPending()
            #expect(reopened.viewKind == .grid)
            #expect(reopened.isQuickFind && reopened.filterQuery == "txt")
            #expect(reopened.selectedIDs == [b.id] && reopened.focusedID == b.id)
            pane.closeTab(pane.selectedTab.id)
            let original = folder.deletingLastPathComponent().appending(path: "original")
            try manager.moveItem(at: folder, to: original)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            pane.reopenClosedTab()
            await pane.browser.loadPending()
            #expect(pane.browser.canReturnToStart)
            #expect(pane.browser.viewKind == .list)
            #expect(pane.browser.visibleItems.isEmpty && pane.browser.selectedIDs.isEmpty)
            try manager.removeItem(at: folder)
            try manager.moveItem(at: original, to: folder)
            pane.browser.retryLoad()
            await pane.browser.loadPending()
            #expect(!pane.browser.canReturnToStart && pane.browser.selectedIDs == [b.id])
            #expect(pane.browser.viewKind == .grid)
        }
    }

    @Test func temporaryBrowsersReturnToThePermanentLocation() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["a.zip"]) { browser, _ in
            let pane = PaneState(browser: browser)
            let first = pane.selectedTab
            let directory = try #require(browser.visibleItems.first { $0.kind == .directory })
            browser.select([directory.id])
            first.beginPeek()
            try #require(first.peek != nil)
            pane.addTab()
            pane.closeTab(first.id)
            pane.reopenClosedTab()
            await pane.browser.loadPending()
            #expect(pane.selectedTab.peek == nil && pane.browser.selectedIDs == [directory.id])

            let zip = try #require(pane.browser.visibleItems.first { $0.name == "a.zip" })
            pane.browser.select([zip.id])
            pane.browser.openArchive(try #require(zip.resource))
            try #require(pane.browser.archive != nil)
            pane.closeTab(pane.selectedTab.id)
            pane.reopenClosedTab()
            await pane.browser.loadPending()
            #expect(pane.browser.archive == nil && pane.browser.selectedIDs == [zip.id])

            pane.browser.showFlat(FlatOptions())
            try #require(pane.browser.flatOptions != nil)
            pane.closeTab(pane.selectedTab.id)
            pane.reopenClosedTab()
            await pane.browser.loadPending()
            #expect(pane.browser.flatOptions == nil && pane.browser.selectedIDs == [zip.id])
            #expect(pane.browser.currentLocation == browser.currentLocation)
        }
    }

    @Test func confirmedPinnedClosePreservesGroupAndValidInsertionSlot() throws {
        let pane = PaneState()
        let a = pane.selectedTab
        let b = pane.addTab()
        let c = pane.addTab()
        let ordinary = pane.addTab()
        pane.createGroup(named: "A", for: a.id)
        let group = try #require(a.group)
        for tab in [a, b, c] {
            pane.setGroup(group, for: tab.id)
            pane.togglePin(tab.id)
        }
        pane.closeTab(b.id)
        pane.confirmPinnedClose(b.id)
        #expect(!pane.canReopenClosedTab)
        pane.selectTab(b.id)
        pane.confirmPinnedClose(b.id)
        pane.reopenClosedTab()
        let reopened = pane.selectedTab
        #expect(reopened.isPinned && reopened.group == group)
        #expect(pane.tabs.map(\.id) == [a.id, reopened.id, c.id, ordinary.id])
        for tab in [a, reopened, c] {
            pane.selectTab(tab.id)
            pane.confirmPinnedClose(tab.id)
        }
        pane.createGroup(named: "A", for: ordinary.id)
        pane.reopenClosedTab()
        #expect(pane.selectedTab.group?.id == group.id)
        #expect(pane.selectedTab.group?.name == "A 2")
        #expect(pane.tabs.first === pane.selectedTab && pane.tabs.last === ordinary)
    }

    @Test func missingLockedTargetKeepsHistoryWithoutRebindingTheLock() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WindowSessionStore(url: url)
        let session = store.open(UUID(), multiple: true) { _ in }
        let original = session.space.id
        let source = session.workspace.activePane
        let target = PaneState(browser: BrowserState(client: nil))
        let tab = LocationTab()
        tab.browser.updateFilter("closed-only")
        target.absorb([tab])
        target.closeTab(tab.id)
        session.workspace.layout.restore(.split(PaneDivider(axis: .horizontal),
                                                first: .leaf(.browser(target)), second: .leaf(.browser(source))),
                                         active: source.id, target: target.id, lockedTargetID: target.id)
        try store.addSpace(SpaceConfiguration(name: "Two"), activatingIn: session)
        try store.activate(original, in: session)
        let layout = session.workspace.layout
        #expect(layout.left.id != target.id)
        #expect(layout.lockedTargetID == target.id && layout.targetPane == nil)
        #expect(!layout.activePane.canReopenClosedTab)
        layout.left.reopenClosedTab()
        #expect(layout.left.browser.filterQuery == "closed-only")
        #expect(layout.targetPane == nil)
    }

    @Test func onlySameWindowAndSpaceRecoverTheirPaneHistory() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WindowSessionStore(url: url)
        let id = UUID(), otherID = UUID()
        let session = store.open(id, multiple: true) { _ in }
        let other = store.open(otherID, multiple: true) { _ in }
        let original = session.space.id
        let pane = session.workspace.activePane
        let tab = pane.addTab()
        tab.browser.updateFilter("closed-only")
        pane.closeTab(tab.id)
        session.workspace.layout.toggleSplit()
        #expect(!session.workspace.activePane.canReopenClosedTab)
        #expect(!other.workspace.activePane.canReopenClosedTab)
        try store.addSpace(SpaceConfiguration(name: "Two"), activatingIn: session)
        #expect(!session.workspace.activePane.canReopenClosedTab)
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("closed-only"))
        try store.activate(original, in: session)
        let left = session.workspace.layout.left
        #expect(!session.workspace.activePane.canReopenClosedTab)
        left.reopenClosedTab()
        #expect(left.browser.filterQuery == "closed-only")
        left.closeTab(left.selectedTab.id)
        store.close(otherID)
        store.close(id)
        let newWindow = store.open(id, multiple: false) { _ in }
        #expect(!newWindow.workspace.layout.left.canReopenClosedTab)
    }
}
