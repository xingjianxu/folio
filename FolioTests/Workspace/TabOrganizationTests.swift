import Testing
@testable import Folio

struct TabOrganizationTests {
    @Test func sortingSameNameTabsMovesGroupsWithoutChangingSelection() throws {
        let pane = PaneState()
        let first = pane.selectedTab
        let second = pane.addTab()
        let third = pane.addTab()
        let fourth = pane.addTab()
        #expect(first.browser.directory?.name == second.browser.directory?.name)
        pane.createGroup(named: " A ", for: first.id)
        let a = try #require(first.group)
        #expect(a.name == "A")
        pane.setGroup(a, for: third.id)
        pane.createGroup(named: "B", for: second.id)
        let b = try #require(second.group)
        pane.setGroup(b, for: fourth.id)
        #expect(pane.tabs.map(\.id) == [first.id, third.id, second.id, fourth.id])

        #expect(pane.moveTab(fourth.id, onto: second.id))
        #expect(pane.tabs.map(\.id) == [first.id, third.id, fourth.id, second.id])
        #expect(pane.moveTab(first.id, onto: fourth.id))
        #expect(pane.tabs.map(\.id) == [fourth.id, second.id, first.id, third.id])
        #expect(pane.moveTab(third.id, onto: second.id))
        #expect(pane.tabs.map(\.id) == [first.id, third.id, fourth.id, second.id])
        #expect(pane.tabs.map(\.group) == [a, a, b, b])
        #expect(pane.selectedTab === fourth)
    }

    @Test func pinnedTabSurvivesOrdinaryAndLastTabClose() {
        let pane = PaneState()
        let first = pane.selectedTab
        let pinned = pane.addTab()
        pane.togglePin(pinned.id)
        #expect(pane.tabs.first === pinned)
        #expect(!pane.moveTab(first.id, onto: pinned.id))
        pane.selectTab(first.id)
        pane.closeTab(pinned.id)
        #expect(pane.selectedTab === first)
        pane.closeTab(first.id)
        pane.closeTab(pinned.id)
        #expect(pane.tabs.map(\.id) == [pinned.id])
        #expect(pane.selectedTab === pinned)
        pane.togglePin(pinned.id)
        pane.closeTab(pinned.id)
        #expect(pane.selectedTab === pinned)
    }

    @Test func sameNameLocationsAreScopedToTheirPaneAndKeepBrowserState() throws {
        let layout = PaneLayout()
        layout.toggleSplit()
        let left = layout.left
        let right = try #require(layout.right)
        let first = left.selectedTab
        let selected = left.addTab()
        let other = right.selectedTab
        #expect(first.browser.directory?.name == selected.browser.directory?.name)
        left.createGroup(named: "A", for: first.id)
        right.createGroup(named: "A", for: other.id)
        let a = try #require(first.group)
        #expect(other.group?.id != a.id)
        left.setGroup(other.group, for: selected.id)
        left.createGroup(named: " A ", for: selected.id)
        left.createGroup(named: "  ", for: selected.id)
        #expect(selected.group == nil)
        #expect(!left.moveTab(other.id, onto: first.id))
        #expect(!left.moveTab(first.id, onto: other.id))
        #expect(!left.moveTab(first.id, onto: first.id))

        selected.selectedIDs = ["report"]
        selected.scrollAnchor = "photo-2"
        selected.browser.reverseSortOrder()
        #expect(left.moveTab(first.id, onto: selected.id))
        #expect(left.tabs.map(\.id) == [selected.id, first.id])
        #expect(left.selectedTab === selected)
        #expect(left.selectedTab.selectedIDs == ["report"])
        #expect(left.selectedTab.scrollAnchor == "photo-2")
        #expect(!left.browser.isAscending)
        #expect(right.selectedTab === other)
        #expect(layout.activePane === right)
        #expect(right.browser.isAscending)
    }

    @Test func pinnedLocationsCanReorderAndRejoinTheirGroup() throws {
        let pane = PaneState()
        let first = pane.selectedTab
        let second = pane.addTab()
        let ordinary = pane.addTab()
        pane.createGroup(named: "A", for: first.id)
        let group = try #require(first.group)
        pane.setGroup(group, for: second.id)
        pane.togglePin(first.id)
        pane.togglePin(second.id)
        #expect(pane.moveTab(first.id, onto: second.id))
        #expect(pane.tabs.map(\.id) == [second.id, first.id, ordinary.id])
        #expect(!pane.moveTab(first.id, onto: ordinary.id))
        #expect(pane.selectedTab === ordinary)
        pane.closeTab(ordinary.id)
        pane.closeTab(first.id)
        #expect(pane.selectedTab === first)
        #expect(pane.tabs.map(\.id) == [second.id, first.id])
        pane.togglePin(second.id)
        pane.togglePin(first.id)
        #expect(pane.tabs.map(\.group) == [group, group])
        pane.setGroup(nil, for: second.id)
        pane.closeTab(first.id)
        #expect(pane.groups.isEmpty)
        pane.setGroup(group, for: second.id)
        #expect(second.group == nil)
        #expect(!pane.moveTab(first.id, onto: second.id))
    }
}
