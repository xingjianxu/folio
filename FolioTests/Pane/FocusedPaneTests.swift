import Testing
@testable import Folio

struct FocusedPaneTests {
    @Test func commandsFollowSelectedLocationAndIgnoreDetachedPane() throws {
        let task = TaskTab()
        let layout = task.layout
        layout.toggleSplit()
        let right = try #require(layout.right)
        layout.activate(layout.left)
        layout.activate(right)
        let first = right.selectedTab
        let next = right.addTab()
        task.isInspectorPresented = true
        task.browser.reverseSortOrder()
        #expect(!next.browser.isAscending)
        #expect(first.browser.isAscending)
        #expect(layout.left.browser.isAscending)

        layout.activate(layout.left)
        layout.toggleSplit()
        layout.activate(right)
        #expect(task.activePane === layout.left)
        #expect(task.browser.isAscending)
    }
}
