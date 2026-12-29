import AppKit
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct PointerNavigationTests {
    typealias Sample = SampleDirectorySource

    @Test func middleClickUsesTheGroupedProjectionAndVerifiesTheDirectory() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let folder = try #require(browser.visibleItems.first)
            let destination = try #require(folder.destination)
            browser.groupSpec = GroupSpec(levels: [.asc(.kind)])
            let groups = browser.groupedSnapshot(for: browser.visibleItems).visibleRows(collapsedPaths: [])
            let display = NativeFileTable(browser: browser, viewport: BrowserViewport(), listing: browser.listing,
                                          items: browser.visibleItems, groups: groups, outline: nil, label: "Test",
                                          metrics: .init(rowHeight: 28, spacing: 0)) { _ in AnyView(EmptyView()) }
            let pane = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            #expect(browser.item(at: 0)?.id == folder.id)
            #expect(display.pointerHit(at: 0) == nil)
            #expect(!layout.openDirectoryTab(item: display.pointerHit(at: 0)?.item, in: browser))
            #expect(pane.tabs.count == 1)

            let hit = try #require(display.pointerHit(at: 1)?.item)
            #expect(hit.id == folder.id)
            try #require(layout.openDirectoryTab(item: hit, in: browser))
            await pane.browser.loadPending()
            #expect(pane.browser.currentLocation == destination)
            pane.closeTab(pane.selectedTab.id)

            let original = root.appending(path: folder.name)
            try FileManager.default.moveItem(at: original, to: root.appending(path: "Moved"))
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            try #require(layout.openDirectoryTab(item: hit, in: browser))
            await pane.browser.loadPending()
            #expect(pane.browser.currentLocation == browser.currentLocation)
            #expect(pane.browser.failedLocation == destination)
        }
    }

    @Test func middleClickBranchesOnlyThePointedPaneAndPreservesSelectionAndAnchor() throws {
        let layout = PaneLayout()
        let pane = layout.left
        let origin = pane.browser
        origin.navigate(to: Sample.album)
        origin.select(["album-project"])
        origin.scrollAnchor = "travel-photo"
        origin.reverseSortOrder()
        let folder = try #require(origin.visibleItems.first { $0.name == "封面" })
        layout.toggleSplit()
        let right = try #require(layout.right)
        #expect(layout.openDirectoryTab(item: folder, in: origin))
        #expect(layout.activePane === pane)
        #expect(right.tabs.count == 1)
        #expect(right.browser.currentLocation == Sample.root)
        #expect(pane.tabs.count == 2)
        let child = pane.browser
        #expect(child.currentLocation == Sample.cover)
        #expect(child.selectedIDs.isEmpty)
        #expect(!child.isAscending)
        #expect(!layout.openDirectoryTab(item: folder, in: origin))
        let context = CommandContext(layout: layout, presentation: CommandPresentation())
        BrowserCommand.back.perform(in: context)
        #expect(child.currentLocation == Sample.album)
        #expect(child.focusedID == "album-project")
        #expect(child.scrollAnchor == "travel-photo")
        BrowserCommand.forward.perform(in: context)
        #expect(child.currentLocation == Sample.cover)
        pane.closeTab(pane.selectedTab.id)
        #expect(pane.browser === origin)
        #expect(origin.selectedIDs == ["album-project"])
        #expect(origin.scrollAnchor == "travel-photo")
        #expect(!origin.canGoForward)
    }

    @Test func directoryBackAndForwardRestoreTheOriginalSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Keep.txt"]) { origin, _ in
            let file = try #require(origin.visibleItems.first { $0.name == "Keep.txt" })
            let folder = try #require(origin.visibleItems.first { $0.name == "subfolder" })
            let destination = try #require(folder.destination)
            origin.select([file.id])
            origin.scrollAnchor = folder.id
            let child = BrowserState(client: origin.localFiles)
            child.openLocationTab(at: destination, from: origin)
            await child.loadPending()
            #expect(child.currentLocation == destination)
            #expect(child.selectedIDs.isEmpty)
            let context = CommandContext(browser: child)
            BrowserCommand.back.perform(in: context)
            await child.loadPending()
            #expect(child.currentLocation == origin.currentLocation)
            #expect(child.selectedIDs == [file.id])
            #expect(child.scrollAnchor == folder.id)
            BrowserCommand.forward.perform(in: context)
            await child.loadPending()
            #expect(child.currentLocation == destination)
            #expect(origin.selectedIDs == [file.id])
            #expect(!origin.canGoForward)
        }
    }

    @Test func missingRowsFilesAndBusyDirectoriesStayInPlace() throws {
        let layout = PaneLayout()
        let browser = layout.left.browser
        browser.navigate(to: Sample.album)
        let file = try #require(browser.visibleItems.first { $0.kind == .file })
        let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
        #expect(!layout.openDirectoryTab(item: file, in: browser))
        #expect(!layout.openDirectoryTab(item: nil, in: browser))
        browser.isOpening = true
        #expect(!layout.openDirectoryTab(item: folder, in: browser))
        browser.isOpening = false
        browser.navigate(to: Sample.unreadable)
        #expect(!layout.openDirectoryTab(item: folder, in: browser))
        #expect(layout.left.tabs.count == 1)
    }

    @Test func onlyCommandWithOptionalShiftRequestsADirectoryTab() {
        #expect(NSEvent.ModifierFlags.command.opensDirectoryTab)
        #expect(NSEvent.ModifierFlags([.command, .shift]).opensDirectoryTab)
        for flags: NSEvent.ModifierFlags in [[], .shift, .option, [.command, .option], [.command, .control],
                                            [.command, .shift, .option], [.command, .shift, .control]] {
            #expect(!flags.opensDirectoryTab)
        }
    }

    @Test func scrollOneStepPerGestureAndIgnoreVerticalAndMomentum() {
        var input = PointerScroll()
        func step(_ x: CGFloat, _ y: CGFloat, _ phase: NSEvent.Phase, momentum: NSEvent.Phase = []) -> Int? {
            input.step(x: x, y: y, phase: phase, momentum: momentum, horizontalOnly: true)
        }
        #expect(step(1, 8, .began) == nil)
        #expect(step(80, 2, .changed) == nil)
        #expect(step(5, 1, .began) == nil)
        #expect(step(55, 1, .changed) == -1)
        #expect(step(90, 1, .changed) == nil)
        #expect(step(80, 1, [], momentum: .changed) == nil)
        #expect(step(-65, 0, .began) == 1)
        #expect(step(90, 0, []) == nil)
        #expect(input.step(x: 0, y: 1, phase: [], momentum: [], horizontalOnly: false) == -1)
    }

    @Test func tabStepsStopAtBoundsAndZoomUsesValidMetrics() {
        let list = WorkspaceState()
        let first = list.selectedTab
        let last = list.addTab()
        list.stepTab(by: 1)
        #expect(list.selectedTab === last)
        list.stepTab(by: -1)
        list.stepTab(by: -1)
        #expect(list.selectedTab === first)
        let rows = FolioRowMetrics(rowHeight: 27, spacing: 13)
        #expect(rows.zoom(by: 1) == .init(rowHeight: 31, spacing: 13))
        #expect(rows.zoom(by: -20).rowHeight == 20)
        #expect(rows.zoom(by: 20).rowHeight == 96)
        let minimum = FolioRowMetrics(rowHeight: 20, spacing: 0)
        #expect(minimum.zoom(by: -1) == minimum)
        #expect(minimum.zoom(by: 1).zoom(by: -1) == minimum)
    }
}
