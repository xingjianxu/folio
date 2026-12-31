import Foundation
import Observation

struct TabGroup: Identifiable, Equatable, Codable {
    private(set) var id = UUID()
    var name: String

    // Across windows a name may refer to unrelated groups. Keep the UUID so
    // additional members rejoin the same group after a name collision.
    func imported(into existing: [TabGroup]) -> TabGroup {
        if let match = existing.first(where: { $0.id == id }) { return match }
        var result = self
        var suffix = 2
        while existing.contains(where: { $0.name.localizedCaseInsensitiveCompare(result.name) == .orderedSame }) {
            result.name = "\(name) \(suffix)"
            suffix += 1
        }
        return result
    }
}

protocol GroupedItem: Identifiable<UUID> {
    var group: TabGroup? { get }
    var isPinned: Bool { get }
}

extension LocationTab: GroupedItem {}
extension SpaceConfiguration: GroupedItem {}

extension Array where Element: GroupedItem {
    // Groups stay contiguous within each of the pinned and ordinary sections.
    mutating func insertGrouped(_ item: Element, before targetID: UUID? = nil) {
        let index: Int
        if let group = item.group,
           let last = lastIndex(where: { $0.group == group && $0.isPinned == item.isPinned }) {
            index = last + 1
        } else if let target = firstIndex(where: { $0.id == targetID && $0.isPinned == item.isPinned }) {
            if let group = self[target].group {
                index = firstIndex { $0.group == group && $0.isPinned == item.isPinned } ?? target
            } else {
                index = target
            }
        } else if item.isPinned {
            index = firstIndex { !$0.isPinned } ?? endIndex
        } else {
            index = endIndex
        }
        insert(item, at: index)
    }

    /// Reorder members inside a group, or move the entire group past its neighbor.
    mutating func moveGrouped(from source: Int, onto target: Int) {
        let withinGroup = self[source].group == self[target].group
        func block(at index: Int) -> Range<Int> {
            guard !withinGroup, let group = self[index].group else { return index..<(index + 1) }
            let pinned = self[index].isPinned
            let member = { (item: Element) in item.isPinned == pinned && item.group == group }
            let start = firstIndex(where: member) ?? index
            let end = lastIndex(where: member) ?? index
            return start..<(end + 1)
        }
        let from = block(at: source)
        let to = block(at: target)
        let moving = self[from]
        removeSubrange(from)
        insert(contentsOf: moving, at: source < target ? to.upperBound - from.count : to.lowerBound)
    }
}

@Observable
class TabList {
    struct ClosedTab {
        let index: Int
        let pinned: Bool
        let group: TabGroup?
        let browser: BrowserState.TabSnapshot
    }

    private(set) var tabs: [LocationTab]
    private(set) var selectedTab: LocationTab
    var closedTabs: [ClosedTab] = []
    var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    init(initial: LocationTab) {
        tabs = [initial]
        selectedTab = initial
    }

    var groups: [TabGroup] {
        var seen = Set<TabGroup.ID>()
        return tabs.compactMap(\.group).filter { seen.insert($0.id).inserted }
    }

    func makeTab() -> LocationTab { LocationTab() }

    @discardableResult
    func addTab() -> LocationTab {
        let tab = makeTab()
        tabs.append(tab)
        selectedTab = tab
        return tab
    }

    func selectTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        selectedTab = tab
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), !tabs[index].isPinned, tabs.count > 1 else { return }
        close(at: index)
    }

    /// A confirmation belongs to one specific tab, not to the current index.
    func confirmPinnedClose(_ id: UUID) {
        guard tabs.count > 1, selectedTab.id == id, selectedTab.isPinned,
              let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        close(at: index)
    }

    // Detaching and docking also remove a tab, but leave it open elsewhere.
    private func close(at index: Int) {
        let tab = tabs[index]
        closedTabs.append(ClosedTab(index: index, pinned: tab.isPinned, group: tab.group,
                                    browser: tab.permanentBrowser.tabSnapshot))
        if closedTabs.count > 20 { closedTabs.removeFirst() }
        remove(at: index)
    }

    func reopenClosedTab() {
        guard let saved = closedTabs.popLast() else { return }
        let tab = makeTab()
        tab.isPinned = saved.pinned
        tab.group = saved.group?.imported(into: groups)
        saved.browser.restore(into: tab.permanentBrowser)
        tabs.insert(tab, at: insertionIndex(for: tab, near: saved.index))
        selectedTab = tab
    }

    // Tab order may have changed. The original slot must still respect
    // the pin boundary and cannot split a different group.
    private func insertionIndex(for tab: LocationTab, near index: Int) -> Int {
        let boundary = tabs.firstIndex { !$0.isPinned } ?? tabs.endIndex
        let section = tab.isPinned ? tabs[..<boundary] : tabs[boundary...]
        if let group = tab.group, let first = section.firstIndex(where: { $0.group == group }),
           let last = section.lastIndex(where: { $0.group == group }) {
            return min(max(first, index), last + 1)
        }
        let slot = min(max(section.startIndex, index), section.endIndex)
        if slot > section.startIndex, slot < section.endIndex,
           let group = section[slot].group, section[slot - 1].group == group {
            return section.firstIndex { $0.group == group } ?? slot
        }
        return slot
    }

    private func remove(at index: Int) {
        let removed = tabs.remove(at: index)
        if selectedTab === removed {
            selectedTab = tabs[min(index, tabs.count - 1)]
        }
    }

    /// A detached tab must have a neighbor to leave behind, even when pinned.
    func detachTab(_ id: UUID, matchingPin pin: Bool? = nil) -> LocationTab? {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }),
              pin == nil || tabs[index].isPinned == pin else { return nil }
        let tab = tabs[index]
        remove(at: index)
        return tab
    }

    /// Commit a drop only after both endpoints have been validated. The last tab
    /// cannot be dragged out, even if the source changed while the drag was in flight.
    @discardableResult
    func transferTab(_ id: UUID, to destination: TabList, before targetID: UUID?) -> Bool {
        guard self !== destination else { return false }
        var pin: Bool?
        if let targetID {
            guard let target = destination.tabs.first(where: { $0.id == targetID }) else { return false }
            pin = target.isPinned
        }
        guard let tab = detachTab(id, matchingPin: pin) else { return false }
        if let group = tab.group { tab.group = group.imported(into: destination.groups) }
        destination.place(tab, before: targetID)
        destination.selectedTab = tab
        return true
    }

    func togglePin(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.isPinned.toggle()
        place(tab)
    }

    func availableGroupName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !groups.contains(where: { $0.name == name }) else { return nil }
        return name
    }

    func createGroup(named input: String, for id: UUID) {
        guard let name = availableGroupName(input),
              let tab = tabs.first(where: { $0.id == id }) else { return }
        let wasGrouped = tab.group != nil
        tab.group = TabGroup(name: name)
        if wasGrouped { place(tab) }
    }

    func setGroup(_ group: TabGroup?, for id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }), tab.group != group,
              group == nil || groups.contains(where: { $0 == group }) else { return }
        tab.group = group
        place(tab)
    }

    private func place(_ tab: LocationTab, before targetID: UUID? = nil) {
        tabs.removeAll { $0 === tab }
        tabs.insertGrouped(tab, before: targetID)
    }

    @discardableResult
    func moveTab(_ id: UUID, onto targetID: UUID) -> Bool {
        guard id != targetID,
              let source = tabs.firstIndex(where: { $0.id == id }),
              let target = tabs.firstIndex(where: { $0.id == targetID }),
              tabs[source].isPinned == tabs[target].isPinned else { return false }
        tabs.moveGrouped(from: source, onto: target)
        return true
    }
}

extension TabList {
    /// Folding a pane into another keeps even its final tab. The old
    /// pane leaves the layout, so no replacement or focus change is needed.
    func absorb(_ additional: [LocationTab]) {
        for tab in additional {
            if let group = tab.group { tab.group = group.imported(into: groups) }
            tab.browser.selectionMode = selectedTab.browser.selectionMode
            place(tab)
        }
    }

    func keepOtherTabs(from old: PaneState) {
        selectedTab.isPinned = old.selectedTab.isPinned
        selectedTab.group = old.selectedTab.group
        tabs = old.tabs.map { $0 === old.selectedTab ? selectedTab : $0 }
        for tab in tabs { tab.browser.selectionMode = selectedTab.browser.selectionMode }
    }

    func apply(_ saved: SavedTabs<SavedBrowser?>, keepingLocationsFrom old: PaneState?) {
        guard let old else {
            saved.restore(into: self) { tab, location in
                if let location { tab.browser.restore(location) }
            }
            return
        }
        // Without saved paths, keep the current folder in the selected slot.
        var remaining = old.tabs.filter { $0 !== old.selectedTab }[...]
        let mode = selectedTab.browser.selectionMode
        tabs = saved.entries.enumerated().map { index, entry in
            let tab = index == saved.selected ? old.selectedTab : remaining.popFirst() ?? LocationTab()
            tab.isPinned = entry.pinned
            tab.group = entry.group
            tab.browser.selectionMode = mode
            return tab
        }
        selectedTab = tabs[saved.selected]
        absorb(Array(remaining))
    }
}
