import Testing
@testable import Folio

struct PaneStateTests {
    private typealias Sample = SampleDirectorySource

    @Test func locationTabsKeepSeparateHistoryAndListState() {
        let workspace = WorkspaceState()
        let pane = workspace.activePane
        let first = pane.selectedTab
        #expect(workspace.browser.navigate(to: Sample.projects))
        #expect(workspace.browser.navigate(to: Sample.cover))
        #expect(workspace.browser.goBack())
        workspace.browser.reverseSortOrder()
        first.selectedIDs = ["project-notes"]
        first.scrollAnchor = "folder-album"

        let second = pane.addTab()
        #expect(second.id != first.id)
        #expect(workspace.browser === second.browser)
        #expect(!workspace.browser.canGoBack)
        #expect(workspace.browser.navigate(to: Sample.pages))
        #expect(workspace.browser.goBack())
        second.selectedIDs = ["report"]
        second.scrollAnchor = "photo-2"

        pane.selectTab(first.id)
        #expect(workspace.browser.currentLocation == Sample.projects)
        #expect(!workspace.browser.isAscending)
        #expect(pane.selectedTab.selectedIDs == ["project-notes"])
        #expect(pane.selectedTab.scrollAnchor == "folder-album")
        #expect(workspace.browser.goForward())
        #expect(workspace.browser.currentLocation == Sample.cover)

        pane.selectTab(second.id)
        #expect(workspace.browser.currentLocation == Sample.root)
        #expect(workspace.browser.isAscending)
        #expect(pane.selectedTab.selectedIDs == ["report"])
        #expect(pane.selectedTab.scrollAnchor == "photo-2")
        #expect(workspace.browser.goForward())
        #expect(workspace.browser.currentLocation == Sample.pages)
        #expect(first.browser.currentLocation == Sample.cover)
    }

    @Test func closingTabsPreservesWorkspaceAndOtherPanes() {
        let workspace = WorkspaceState()
        let pane = workspace.activePane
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
        #expect(workspace.browser === last.browser)
        #expect(other.tabs.count == 2)
        #expect(other.selectedTab === untouched)
        #expect(other.browser.currentLocation == Sample.album)
    }
}
