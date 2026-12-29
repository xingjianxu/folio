import Testing
@testable import Folio

struct PaneStateTests {
    private typealias Sample = SampleDirectorySource

    @Test func locationTabsKeepSeparateHistoryAndListState() {
        let task = TaskTab()
        let pane = task.activePane
        let first = pane.selectedTab
        #expect(task.browser.navigate(to: Sample.projects))
        #expect(task.browser.navigate(to: Sample.cover))
        #expect(task.browser.goBack())
        task.browser.reverseSortOrder()
        first.selectedIDs = ["project-notes"]
        first.scrollAnchor = "folder-album"

        let second = pane.addTab()
        #expect(second.id != first.id)
        #expect(task.browser === second.browser)
        #expect(!task.browser.canGoBack)
        #expect(task.browser.navigate(to: Sample.pages))
        #expect(task.browser.goBack())
        second.selectedIDs = ["report"]
        second.scrollAnchor = "photo-2"

        pane.selectTab(first.id)
        #expect(task.browser.currentLocation == Sample.projects)
        #expect(!task.browser.isAscending)
        #expect(pane.selectedTab.selectedIDs == ["project-notes"])
        #expect(pane.selectedTab.scrollAnchor == "folder-album")
        #expect(task.browser.goForward())
        #expect(task.browser.currentLocation == Sample.cover)

        pane.selectTab(second.id)
        #expect(task.browser.currentLocation == Sample.root)
        #expect(task.browser.isAscending)
        #expect(pane.selectedTab.selectedIDs == ["report"])
        #expect(pane.selectedTab.scrollAnchor == "photo-2")
        #expect(task.browser.goForward())
        #expect(task.browser.currentLocation == Sample.pages)
        #expect(first.browser.currentLocation == Sample.cover)
    }

    @Test func closingTabsPreservesTaskAndOtherPanes() {
        let workspace = WorkspaceState()
        let task = workspace.selectedTab
        let pane = task.activePane
        let other = PaneState()
        let untouched = other.addTab()
        #expect(other.browser.navigate(to: Sample.album))

        let first = pane.selectedTab
        let middle = pane.addTab()
        let last = pane.addTab()
        pane.selectTab(middle.id)
        pane.closeTab(first.id)
        #expect(pane.selectedTab === middle)
        pane.closeTab(middle.id)
        #expect(pane.selectedTab === last)
        pane.selectTab(first.id)
        pane.closeTab(last.id)
        #expect(pane.tabs.map(\.id) == [last.id])
        #expect(task.browser === last.browser)
        #expect(workspace.selectedTab === task)
        #expect(workspace.tabs.count == 1)
        #expect(other.tabs.count == 2)
        #expect(other.selectedTab === untouched)
        #expect(other.browser.currentLocation == Sample.album)
    }
}
