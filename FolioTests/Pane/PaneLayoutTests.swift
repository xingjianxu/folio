import Testing
@testable import Folio

struct PaneLayoutTests {
    @Test func workspacePreservesIndependentPanesAndCollapsesToActiveTabs() throws {
        let workspace = WorkspaceState()
        let layout = workspace.layout
        let first = workspace.activePane
        #expect(first.browser.navigate(to: SampleDirectorySource.cover))
        layout.toggleSplit()
        let other = try #require(layout.right)
        #expect(workspace.activePane === other)
        #expect(workspace.browser.currentLocation == SampleDirectorySource.root)
        let tab = other.addTab()
        #expect(tab.browser.navigate(to: SampleDirectorySource.pages))
        layout.resize(to: 0.6, available: 600)
        let second = WorkspaceState()
        #expect(second.layout.right == nil)
        #expect(second.layout.splitRatio == 0.5)
        layout.activate(second.activePane)
        #expect(workspace.activePane === other)
        #expect(workspace.layout.splitRatio == 0.6)
        layout.activate(first)
        #expect(workspace.browser.currentLocation == SampleDirectorySource.cover)
        layout.activate(other)
        layout.toggleSplit()
        #expect(layout.right == nil)
        #expect(layout.left === other)
        #expect(workspace.activePane.selectedTab === tab)
        #expect(workspace.activePane.tabs.count == 2)
        #expect(workspace.browser.currentLocation == SampleDirectorySource.pages)
    }

    @Test func dividerKeepsBothPanesVisibleAndLeftCanBeRetained() {
        let layout = PaneLayout()
        let first = layout.left
        layout.toggleSplit()
        layout.resize(to: -1, available: 500)
        #expect(layout.splitRatio == 0.34)
        layout.resize(to: 2, available: 500)
        #expect(layout.splitRatio == 0.66)
        #expect(layout.leftWidth(available: 300, ratio: layout.splitRatio) == 150)
        layout.activate(first)
        layout.toggleSplit()
        #expect(layout.activePane === first)
        #expect(layout.right == nil)
    }
}
