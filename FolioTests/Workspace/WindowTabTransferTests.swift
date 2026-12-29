import Foundation
import Testing
@testable import Folio

@MainActor
struct WindowTabTransferTests {
    private let policy = MainWindowPolicy(defaults: nil)
    private let strip = UUID()
    private let source = UUID()
    private let destination = UUID()

    private func openBoth() {
        policy.opened(source)
        policy.setAllowsMultiple(true)
        policy.opened(destination)
    }

    @Test func movingLocationPreservesBrowserAndSelectsNeighborAndDestination() {
        openBoth()
        let left = PaneState()
        let right = PaneState()
        let moved = left.addTab()
        let next = left.addTab()
        left.selectTab(moved.id)
        let original = right.selectedTab
        let browser = moved.browser
        #expect(browser.navigate(to: SampleDirectorySource.album))
        browser.reverseSortOrder()
        browser.updateFilter("旅行")
        moved.selectedIDs = ["travel-photo"]
        moved.scrollAnchor = "travel-photo"
        policy.register(strip, list: left, in: source)
        #expect(policy.drop(moved.id, from: strip, in: destination, into: right, before: original.id))
        #expect(left.selectedTab === next)
        #expect(!left.tabs.contains { $0 === moved })
        #expect(right.tabs.map(\.id) == [moved.id, original.id])
        #expect(right.selectedTab === moved)
        #expect(right.browser === browser)
        #expect(right.browser.currentLocation == SampleDirectorySource.album)
        #expect(!right.browser.isAscending)
        #expect(right.browser.filterQuery == "旅行")
        #expect(right.selectedTab.selectedIDs == ["travel-photo"])
        #expect(right.selectedTab.scrollAnchor == "travel-photo")
        #expect(right.browser.goBack())
        #expect(right.browser.currentLocation == SampleDirectorySource.root)
        #expect(original.browser.isAscending)
    }

    @Test func taskKeepsSplitAndPinAndDoesNotJoinUnrelatedGroup() throws {
        let from = WorkspaceState()
        let to = WorkspaceState()
        let active = from.selectedTab
        let moved = from.addTab()
        let member = from.addTab()
        from.selectTab(active.id)
        moved.layout.toggleSplit()
        let right = try #require(moved.layout.right)
        moved.isInspectorPresented = true
        from.createGroup(named: "A", for: moved.id)
        from.setGroup(moved.group, for: member.id)
        from.togglePin(moved.id)
        let existing = to.selectedTab
        to.createGroup(named: "A", for: existing.id)
        #expect(!from.transferTab(moved.id, to: to, before: existing.id))
        #expect(from.transferTab(moved.id, to: to, before: nil))
        #expect(from.selectedTab === active)
        #expect(to.selectedTab === moved)
        #expect(to.selectedTab.activePane === right)
        #expect(to.selectedTab.isInspectorPresented)
        #expect(to.tabs.first === moved)
        #expect(moved.isPinned)
        #expect(moved.group?.id != existing.group?.id)
        #expect(moved.group?.name == "A 2")
        #expect(from.transferTab(member.id, to: to, before: existing.id))
        #expect(moved.group == member.group)
        #expect(existing.group?.name == "A")
        #expect(to.tabs.map(\.id) == [moved.id, member.id, existing.id])
    }

    @Test func abandonedInvalidAndStaleDropsLeaveBothListsUntouched() {
        let left = PaneState()
        let right = PaneState()
        let moved = left.addTab()
        let leftIDs = left.tabs.map(\.id)
        let original = right.selectedTab
        policy.opened(source)
        policy.register(strip, list: left, in: source)
        #expect(!policy.drop(moved.id, from: strip, in: destination, into: right, before: nil))
        #expect(policy.windowToOpen() == source)
        openBoth()
        #expect(left.tabs.map(\.id) == leftIDs)
        #expect(!policy.drop(moved.id, from: strip, in: destination, into: WorkspaceState(), before: nil))
        #expect(!policy.drop(moved.id, from: strip, in: source, into: right, before: nil))
        #expect(!policy.drop(moved.id, from: strip, in: destination, into: right, before: UUID()))
        policy.unregister(strip)
        #expect(!policy.drop(moved.id, from: strip, in: destination, into: right, before: nil))
        policy.register(strip, list: left, in: source)
        policy.closed(destination)
        #expect(!policy.drop(moved.id, from: strip, in: destination, into: right, before: nil))
        policy.opened(destination)
        policy.closed(source)
        #expect(!policy.drop(moved.id, from: strip, in: destination, into: right, before: nil))
        #expect(left.tabs.map(\.id) == leftIDs)
        #expect(left.selectedTab === moved)
        #expect(right.selectedTab === original)
        #expect(right.tabs.count == 1)
        left.closeTab(moved.id)
        #expect(!left.transferTab(moved.id, to: right, before: nil))
        #expect(!left.transferTab(left.selectedTab.id, to: right, before: nil))
    }
}
