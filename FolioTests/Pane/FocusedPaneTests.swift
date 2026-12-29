import Testing
@testable import Folio

struct FocusedPaneTests {
    @Test func commandsFollowSelectedLocationAndIgnoreDetachedPane() throws {
        let workspace = WorkspaceState()
        let layout = workspace.layout
        layout.toggleSplit()
        let right = try #require(layout.right)
        layout.activate(layout.left)
        layout.activate(right)
        let first = right.selectedTab
        let next = right.addTab()
        workspace.isInspectorPresented = true
        workspace.browser.reverseSortOrder()
        #expect(!next.browser.isAscending)
        #expect(first.browser.isAscending)
        #expect(layout.left.browser.isAscending)

        layout.activate(layout.left)
        layout.toggleSplit()
        layout.activate(right)
        #expect(workspace.activePane === layout.left)
        #expect(workspace.browser.isAscending)
    }
}
