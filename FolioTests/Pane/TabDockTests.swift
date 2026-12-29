import Foundation
import Testing
@testable import Folio

@MainActor
struct TabDockTests {
    @Test(arguments: PaneEdge.allCases)
    func dockingPreservesTheOriginalLocationTab(_ edge: PaneEdge) {
        let layout = PaneLayout()
        let source = layout.activePane
        let original = source.selectedTab
        let tab = source.addTab()
        let browser = tab.browser
        #expect(browser.navigate(to: SampleDirectorySource.album))
        browser.reverseSortOrder()
        browser.updateFilter("旅行")
        tab.selectedIDs = ["travel-photo"]
        tab.scrollAnchor = "travel-photo"
        source.createGroup(named: "画册", for: tab.id)
        let group = tab.group
        source.togglePin(tab.id)
        source.selectionMode = .professional

        #expect(layout.dock(tab.id, from: source, at: edge, of: source.id))
        let added = layout.activePane
        guard case let .split(divider, _, _) = layout.root else {
            Issue.record("缺少分隔线")
            return
        }
        #expect(divider.axis == (edge == .left || edge == .right ? PaneAxis.horizontal : .vertical))
        #expect(layout.panes.map(\.id) == (edge == .left || edge == .top ? [added.id, source.id] : [source.id, added.id]))
        #expect(layout.targetPane === source)
        #expect(source.tabs.count == 1)
        #expect(source.selectedTab === original)
        #expect(added.tabs.count == 1)
        #expect(added.selectedTab === tab)
        #expect(added.browser === browser)
        #expect(added.selectionMode == .professional)
        #expect(tab.isPinned && tab.group == group)
        #expect(!browser.isAscending)
        #expect(browser.filterQuery == "旅行")
        #expect(tab.selectedIDs == ["travel-photo"])
        #expect(tab.scrollAnchor == "travel-photo")
        #expect(browser.goBack())
        #expect(browser.currentLocation == SampleDirectorySource.root)
        #expect(browser.goForward())
        #expect(browser.currentLocation == SampleDirectorySource.album)
    }

    @Test func nestedDockKeepsNeighborFocusDividerAndTool() throws {
        let layout = PaneLayout()
        let source = layout.activePane
        let moved = source.selectedTab
        let kept = source.addTab()
        let other = try #require(layout.split(source, along: .horizontal))
        layout.resize(to: 0.4, available: 850)
        let tool = layout.openTool(.terminal)
        #expect(layout.dock(moved.id, from: source, at: .top, of: tool.id))
        #expect(layout.root.leaves.map(\.id) == [source.id, other.id, layout.activePane.id, tool.id])
        #expect(layout.splitRatio == 0.4)
        #expect(layout.activePane.selectedTab === moved)
        #expect(source.selectedTab === kept)
        #expect(layout.targetPane === other)
    }

    @Test func maximizedSourceKeepsIndependentFocusAndLockedTarget() throws {
        let workspace = WorkspaceState(defaultSelection: .professional)
        let layout = workspace.selectedTab.layout
        let target = layout.activePane
        target.browser.navigate(to: SampleDirectorySource.album)
        let source = try #require(layout.split(target, along: .horizontal))
        layout.lockTarget(target)
        let tab = source.addTab()
        tab.browser.select(["notes"])
        tab.browser.focusRow("report")
        layout.toggleMaximized()
        #expect(layout.dock(tab.id, from: source, at: .top, of: source.id))
        #expect(!layout.isMaximized)
        #expect(layout.targetPane === target)
        #expect(layout.activePane.selectionOverride == nil)
        #expect(layout.activePane.selectionMode == .professional)
        #expect(layout.activePane.browser.focusedID == "report")
        #expect(layout.activePane.browser.selectedIDs == ["notes"])
    }

    @Test func lastSelfCancelledAndStaleDropsNeverMutateLayout() throws {
        let layout = PaneLayout()
        let pane = layout.activePane
        let first = pane.selectedTab
        #expect(!layout.dock(first.id, from: pane, at: .left, of: pane.id))
        let tab = pane.addTab()
        #expect(!pane.moveTab(tab.id, onto: tab.id))
        #expect(!layout.dock(UUID(), from: pane, at: .bottom, of: pane.id))
        #expect(!layout.dock(tab.id, from: pane, at: .right, of: UUID()))
        let bounds = CGRect(x: 0, y: 0, width: 170, height: 120)
        #expect(PaneEdge.nearest(to: CGPoint(x: 80, y: 60), in: bounds) == nil)
        #expect(PaneEdge.nearest(to: CGPoint(x: -1, y: 20), in: bounds) == nil)
        #expect(PaneEdge.nearest(to: CGPoint(x: 15, y: 8), in: bounds) == .top)
        #expect(PaneEdge.nearest(to: CGPoint(x: 168, y: 8), in: bounds) == .right)
        #expect(PaneEdge.nearest(to: CGPoint(x: 10, y: 60), in: bounds) == .left)
        #expect(PaneEdge.nearest(to: CGPoint(x: 80, y: 119), in: bounds) == .bottom)
        #expect(!layout.isSplit)
        #expect(pane.tabs.map(\.id) == [first.id, tab.id])
        #expect(pane.selectedTab === tab)

        let other = try #require(layout.split(pane, along: .vertical))
        layout.toggleMaximized()
        #expect(!layout.dock(tab.id, from: pane, at: .left, of: pane.id))
        #expect(layout.isMaximized)
        layout.close(other)
        #expect(!layout.dock(tab.id, from: pane, at: .left, of: other.id))
        #expect(!layout.isSplit)
        #expect(pane.selectedTab === tab)
    }

    @Test func macRegistryRejectsWrongLevelStaleAndDisallowedWindows() {
        let policy = MainWindowPolicy(defaults: nil)
        let window = UUID()
        let other = UUID()
        let layout = PaneLayout()
        let strip = UUID()
        let pane = layout.activePane
        let tab = pane.addTab()
        let drag = TabDrag(id: tab.id, strip: strip, isLocation: true)
        policy.opened(window)
        policy.register(strip, list: pane, in: window)
        #expect(policy.dockingSource(for: drag, in: window, layout: layout) === pane)
        #expect(policy.dockingSource(for: drag, in: window, layout: PaneLayout()) == nil)
        #expect(policy.dockingSource(for: drag, in: other, layout: PaneLayout()) == nil)
        let task = TabDrag(id: tab.id, strip: strip, isLocation: false)
        #expect(policy.dockingSource(for: task, in: window, layout: layout) == nil)
        policy.setAllowsMultiple(true)
        policy.opened(other)
        #expect(policy.dockingSource(for: drag, in: other, layout: PaneLayout()) === pane)
        pane.closeTab(pane.tabs[0].id)
        #expect(policy.dockingSource(for: drag, in: window, layout: layout) == nil)
        pane.addTab()
        policy.unregister(strip)
        #expect(policy.dockingSource(for: drag, in: other, layout: PaneLayout()) == nil)
        #expect(pane.tabs.count == 2)
        #expect(!layout.isSplit)
    }
}
