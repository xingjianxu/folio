import Testing
@testable import Folio

struct WorkspaceStateTests {
    @Test func switchingRestoresEachTasksBrowserAndLayout() {
        let workspace = WorkspaceState()
        let first = workspace.selectedTab
        #expect(first.browser.navigate(to: SampleDirectorySource.cover))
        first.browser.reverseSortOrder()
        first.isInspectorPresented = true

        let second = workspace.addTab()
        #expect(first.id != second.id)
        #expect(workspace.selectedTab === second)
        #expect(second.browser.currentLocation == SampleDirectorySource.root)
        #expect(second.browser.navigate(to: SampleDirectorySource.pages))

        workspace.selectTab(first.id)
        #expect(workspace.selectedTab.browser.currentLocation == SampleDirectorySource.cover)
        #expect(!workspace.selectedTab.browser.isAscending)
        #expect(workspace.selectedTab.isInspectorPresented)

        workspace.selectTab(second.id)
        #expect(workspace.selectedTab.browser.currentLocation == SampleDirectorySource.pages)
        #expect(workspace.selectedTab.browser.isAscending)
        #expect(!workspace.selectedTab.isInspectorPresented)
    }

    @Test func closingSelectedPrefersRightNeighborThenLeft() {
        let workspace = WorkspaceState()
        let first = workspace.selectedTab
        let middle = workspace.addTab()
        let last = workspace.addTab()

        workspace.selectTab(middle.id)
        workspace.closeTab(middle.id)
        #expect(workspace.selectedTab === last)
        workspace.closeTab(last.id)
        #expect(workspace.selectedTab === first)
    }

    @Test func inactiveAndStaleIDsCannotDisplaceSelection() {
        let workspace = WorkspaceState()
        let first = workspace.selectedTab
        let second = workspace.addTab()

        workspace.closeTab(first.id)
        workspace.selectTab(first.id)
        workspace.closeTab(first.id)
        #expect(workspace.tabs.map(\.id) == [second.id])
        #expect(workspace.selectedTab === second)
    }

    @Test func closingOnlyTabLeavesFreshBrowsableSelection() {
        let workspace = WorkspaceState()
        let original = workspace.selectedTab
        #expect(original.browser.navigate(to: SampleDirectorySource.empty))
        workspace.closeTab(original.id)

        let replacement = workspace.selectedTab
        #expect(replacement.id != original.id)
        #expect(workspace.tabs.map(\.id) == [replacement.id])
        #expect(replacement.browser.currentLocation == SampleDirectorySource.root)
        #expect(replacement.browser.navigate(to: SampleDirectorySource.album))
    }
}
