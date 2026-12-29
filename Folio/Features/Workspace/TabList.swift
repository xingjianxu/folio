import Foundation
import Observation

struct TabGroup: Identifiable, Equatable, Codable {
    private(set) var id = UUID()
    var name: String
}

protocol WorkspaceTab: AnyObject, Identifiable<UUID> {
    init()
    var isPinned: Bool { get set }
    var group: TabGroup? { get set }
}

/// Each window and each pane owns its own list. Selection follows the tab object, never its index.
@Observable
class TabList<Tab: WorkspaceTab> {
    private(set) var tabs: [Tab]
    private(set) var selectedTab: Tab
    private let replacesLastTab: Bool

    init(replacesLastTab: Bool, initial: Tab = Tab()) {
        tabs = [initial]
        selectedTab = initial
        self.replacesLastTab = replacesLastTab
    }

    var groups: [TabGroup] {
        var seen = Set<TabGroup.ID>()
        return tabs.compactMap(\.group).filter { seen.insert($0.id).inserted }
    }

    func makeTab() -> Tab { Tab() }

    @discardableResult
    func addTab() -> Tab {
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
        guard let index = tabs.firstIndex(where: { $0.id == id }), !tabs[index].isPinned else { return }
        if tabs.count == 1 {
            guard replacesLastTab else { return }
            let replacement = Tab()
            tabs = [replacement]
            selectedTab = replacement
            return
        }

        remove(at: index)
    }

    /// A confirmation belongs to one specific tab, not to the current index.
    func confirmPinnedClose(_ id: UUID) {
        guard tabs.count > 1, selectedTab.id == id, selectedTab.isPinned,
              let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        remove(at: index)
    }

    private func remove(at index: Int) {
        let removed = tabs.remove(at: index)
        if selectedTab === removed {
            selectedTab = tabs[min(index, tabs.count - 1)]
        }
    }

    /// A detached tab must have a neighbor to leave behind, even when pinned.
    func detachTab(_ id: UUID, matchingPin pin: Bool? = nil) -> Tab? {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }),
              pin == nil || tabs[index].isPinned == pin else { return nil }
        let tab = tabs[index]
        remove(at: index)
        return tab
    }

    /// Commit a drop only after both endpoints have been validated. A hidden last tab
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
        if let group = tab.group { tab.group = destination.importGroup(group) }
        destination.place(tab, before: targetID)
        destination.selectedTab = tab
        return true
    }

    // Two windows may have unrelated groups with the same name. Keep the UUID
    // so additional members from the source rejoin the imported group.
    private func importGroup(_ group: TabGroup) -> TabGroup {
        let existing = groups
        if let match = existing.first(where: { $0.id == group.id }) { return match }
        var result = group
        var suffix = 2
        while existing.contains(where: { $0.name == result.name }) {
            result.name = "\(group.name) \(suffix)"
            suffix += 1
        }
        return result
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

    // Groups stay contiguous within each of the pinned and ordinary sections.
    private func place(_ tab: Tab, before targetID: UUID? = nil) {
        tabs.removeAll { $0 === tab }
        let index: Int
        if let group = tab.group,
           let last = tabs.lastIndex(where: { $0.group == group && $0.isPinned == tab.isPinned }) {
            index = last + 1
        } else if let target = tabs.firstIndex(where: { $0.id == targetID && $0.isPinned == tab.isPinned }) {
            if let group = tabs[target].group {
                index = tabs.firstIndex { $0.group == group && $0.isPinned == tab.isPinned } ?? target
            } else {
                index = target
            }
        } else if tab.isPinned {
            index = tabs.firstIndex { !$0.isPinned } ?? tabs.endIndex
        } else {
            index = tabs.endIndex
        }
        tabs.insert(tab, at: index)
    }

    /// Reorder individual tabs inside a group, or move the group as a unit past another group.
    @discardableResult
    func moveTab(_ id: UUID, onto targetID: UUID) -> Bool {
        guard id != targetID,
              let source = tabs.firstIndex(where: { $0.id == id }),
              let target = tabs.firstIndex(where: { $0.id == targetID }),
              tabs[source].isPinned == tabs[target].isPinned else { return false }
        let withinGroup = tabs[source].group == tabs[target].group
        func block(at index: Int) -> Range<Int> {
            guard !withinGroup, let group = tabs[index].group else { return index..<(index + 1) }
            let member = { (tab: Tab) in tab.isPinned == self.tabs[index].isPinned && tab.group == group }
            let start = tabs.firstIndex(where: member) ?? index
            let end = tabs.lastIndex(where: member) ?? index
            return start..<(end + 1)
        }
        let from = block(at: source)
        let to = block(at: target)
        let moving = tabs[from]
        tabs.removeSubrange(from)
        tabs.insert(contentsOf: moving, at: source < target ? to.upperBound - from.count : to.lowerBound)
        return true
    }
}

extension TabList where Tab == LocationTab {
    /// Folding a pane into another keeps even its final tab. The old
    /// pane leaves the layout, so no replacement or focus change is needed.
    func absorb(_ additional: [LocationTab]) {
        for tab in additional {
            if let group = tab.group { tab.group = importGroup(group) }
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
