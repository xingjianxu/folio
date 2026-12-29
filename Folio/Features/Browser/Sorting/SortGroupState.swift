import Foundation

extension BrowserState {
    // MARK: - Sort Priority Chain Controls

    /// Quick click on a column header: toggles direction when already primary,
    /// otherwise promotes this column key to the top of the chain without
    /// touching filters, grouping, or collapsed group states.
    func sortByColumn(_ key: SortKey, defaultDirection: SortDirection = .asc) {
        directorySizes.order = .name
        if manualOrderMode == .manual {
            restoreAutomaticSort(clearPins: false)
        }
        var next = sortSpec
        if let first = next.keys.first, first.key.matchesColumnID != nil,
           first.key.matchesColumnID == key.matchesColumnID {
            next.keys[0].direction = first.direction.reversed
        } else {
            next.keys.removeAll {
                if let col = key.matchesColumnID { return $0.key.matchesColumnID == col }
                return $0.key == key
            }
            let entry = SortKeySpec(key: key, direction: defaultDirection)
            next.keys.insert(entry, at: 0)
            if next.keys.count > SortSpec.maxKeys {
                next.keys = Array(next.keys.prefix(SortSpec.maxKeys))
            }
        }
        sortSpec = next
    }

    /// Replace the primary sort strategy while preserving global preferences,
    /// filters, grouping, and collapsed group states.
    func setPrimarySort(_ key: SortKey, direction: SortDirection = .asc) {
        directorySizes.order = .name
        if manualOrderMode == .manual && key != .manual {
            restoreAutomaticSort(clearPins: false)
        }
        var next = sortSpec
        next.keys = [SortKeySpec(key: key, direction: direction)]
        sortSpec = next
    }

    func addSortKey(_ key: SortKey, direction: SortDirection = .asc) {
        guard sortSpec.keys.count < SortSpec.maxKeys else { return }
        directorySizes.order = .name
        if manualOrderMode == .manual {
            restoreAutomaticSort(clearPins: false)
        }
        var next = sortSpec
        next.keys.append(SortKeySpec(key: key, direction: direction))
        sortSpec = next
    }

    func removeSortKey(id: UUID) {
        var next = sortSpec
        next.keys.removeAll { $0.id == id }
        if next.keys.isEmpty {
            next.keys = [.asc(.name())]
        }
        sortSpec = next
    }

    func moveSortKeys(fromOffsets source: IndexSet, toOffset destination: Int) {
        directorySizes.order = .name
        var next = sortSpec
        let moving = source.sorted().compactMap { next.keys.indices.contains($0) ? next.keys[$0] : nil }
        guard !moving.isEmpty else { return }
        let removedBefore = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) where next.keys.indices.contains(index) {
            next.keys.remove(at: index)
        }
        let insertAt = max(0, min(next.keys.count, destination - removedBefore))
        next.keys.insert(contentsOf: moving, at: insertAt)
        sortSpec = next
    }

    @discardableResult
    func moveSortKey(id: UUID, by delta: Int) -> Bool {
        guard delta != 0, let index = sortSpec.keys.firstIndex(where: { $0.id == id }) else { return false }
        let target = index + delta
        guard sortSpec.keys.indices.contains(target) else { return false }
        directorySizes.order = .name
        var next = sortSpec
        next.keys.swapAt(index, target)
        sortSpec = next
        return true
    }

    func toggleSortKeyDirection(id: UUID) {
        guard let index = sortSpec.keys.firstIndex(where: { $0.id == id }) else { return }
        var next = sortSpec
        next.keys[index].direction = next.keys[index].direction.reversed
        sortSpec = next
    }

    func setSortKeyNullPlacement(id: UUID, nulls: NullPlacement?) {
        guard let index = sortSpec.keys.firstIndex(where: { $0.id == id }) else { return }
        var next = sortSpec
        next.keys[index].nulls = nulls
        sortSpec = next
    }

    func updateSortKey(id: UUID, _ update: (inout SortKey) -> Void) {
        guard let index = sortSpec.keys.firstIndex(where: { $0.id == id }) else { return }
        var next = sortSpec
        update(&next.keys[index].key)
        sortSpec = next
    }

    func setDirectoryPlacement(_ placement: DirectoryPlacement) {
        var next = sortSpec
        next.directoryPlacement = placement
        sortSpec = next
    }

    func setSortNullPlacement(_ placement: NullPlacement) {
        var next = sortSpec
        next.nullPlacement = placement
        sortSpec = next
    }

    func setPinnedFirst(_ enabled: Bool) {
        var next = sortSpec
        next.pinnedFirst = enabled
        sortSpec = next
    }

    /// Snapshots a fresh deterministic random seed and activates random sorting
    /// without altering filters or group state.
    func reshuffleRandomSort(seed: UInt64 = SortCollation.generateRandomSeed()) {
        directorySizes.order = .name
        if manualOrderMode == .manual {
            restoreAutomaticSort(clearPins: false)
        }
        var next = sortSpec
        if let index = next.keys.firstIndex(where: {
            if case .random = $0.key { return true }
            return false
        }) {
            next.keys[index].key = .random(seed: seed)
        } else {
            next.keys.insert(.asc(.random(seed: seed)), at: 0)
            if next.keys.count > SortSpec.maxKeys {
                next.keys = Array(next.keys.prefix(SortSpec.maxKeys))
            }
        }
        sortSpec = next
    }

    /// Resets sorting back to default natural ascending without clearing filters,
    /// groups, or collapsed group states.
    func resetSortSpec() {
        directorySizes.order = .name
        sortSpec = .default
    }

    // MARK: - Multi-Level Grouping Controls

    func setSingleGroup(_ key: GroupKey, direction: SortDirection = .asc) {
        var next = groupSpec
        next.levels = [GroupKeySpec(key: key, direction: direction)]
        groupSpec = next
    }

    func addGroupLevel(_ key: GroupKey, direction: SortDirection = .asc) {
        guard groupSpec.levels.count < GroupSpec.maxLevels else { return }
        var next = groupSpec
        next.levels.append(GroupKeySpec(key: key, direction: direction))
        groupSpec = next
    }

    func removeGroupLevel(id: UUID) {
        var next = groupSpec
        next.levels.removeAll { $0.id == id }
        groupSpec = next
    }

    func moveGroupLevels(fromOffsets source: IndexSet, toOffset destination: Int) {
        var next = groupSpec
        let moving = source.sorted().compactMap { next.levels.indices.contains($0) ? next.levels[$0] : nil }
        guard !moving.isEmpty else { return }
        let removedBefore = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) where next.levels.indices.contains(index) {
            next.levels.remove(at: index)
        }
        let insertAt = max(0, min(next.levels.count, destination - removedBefore))
        next.levels.insert(contentsOf: moving, at: insertAt)
        groupSpec = next
    }

    @discardableResult
    func moveGroupLevel(id: UUID, by delta: Int) -> Bool {
        guard delta != 0, let index = groupSpec.levels.firstIndex(where: { $0.id == id }) else { return false }
        let target = index + delta
        guard groupSpec.levels.indices.contains(target) else { return false }
        var next = groupSpec
        next.levels.swapAt(index, target)
        groupSpec = next
        return true
    }

    func toggleGroupLevelDirection(id: UUID) {
        guard let index = groupSpec.levels.firstIndex(where: { $0.id == id }) else { return }
        var next = groupSpec
        next.levels[index].direction = next.levels[index].direction.reversed
        groupSpec = next
    }

    func setGroupLevelNullPlacement(id: UUID, nulls: NullPlacement?) {
        guard let index = groupSpec.levels.firstIndex(where: { $0.id == id }) else { return }
        var next = groupSpec
        next.levels[index].nulls = nulls
        groupSpec = next
    }

    func updateGroupLevel(id: UUID, _ update: (inout GroupKey) -> Void) {
        guard let index = groupSpec.levels.firstIndex(where: { $0.id == id }) else { return }
        var next = groupSpec
        update(&next.levels[index].key)
        groupSpec = next
    }

    func setGroupNullPlacement(_ placement: NullPlacement) {
        var next = groupSpec
        next.nullPlacement = placement
        groupSpec = next
    }

    func clearGrouping() {
        groupSpec = GroupSpec(nullPlacement: groupSpec.nullPlacement, levels: [])
        collapsedGroupPaths.removeAll()
    }

    // MARK: - Collapse / Expand & Group Selection

    @discardableResult
    func toggleGroupCollapsed(_ path: GroupPath) -> Bool {
        if collapsedGroupPaths.remove(path) != nil {
            return false
        } else {
            collapsedGroupPaths.insert(path)
            return true
        }
    }

    func collapseAllGroups(in snapshot: GroupedSnapshot? = nil) {
        let target = snapshot ?? groupedSnapshot(for: visibleItems)
        for path in target.allGroupPaths {
            collapsedGroupPaths.insert(path)
        }
    }

    func expandAllGroups() {
        collapsedGroupPaths.removeAll()
    }

    func groupedSnapshot(for items: [BrowserItem]) -> GroupedSnapshot {
        GroupedSnapshot.build(
            items: items,
            groupSpec: groupSpec,
            sortSpec: effectiveSortSpecForGrouping,
            isPinned: isPinned,
            manualOrder: manualOrder
        )
    }

    private var effectiveSortSpecForGrouping: SortSpec {
        var spec = sortSpec
        if manualOrderMode == .manual || hasPinnedItems {
            spec.pinnedFirst = true
        }
        return spec
    }

    func groupSelectionState(for path: GroupPath, in snapshot: GroupedSnapshot) -> GroupSelectionState {
        snapshot.selectionState(for: path, selectedIDs: selectedIDs)
    }

    /// Selects every member under `path` (including sub-groups, even when collapsed).
    func selectGroup(_ path: GroupPath, in snapshot: GroupedSnapshot) {
        let members = snapshot.memberIDs(for: path)
        guard !members.isEmpty else { return }
        select(selectedIDs.union(members), focus: focusedID ?? members.first)
    }

    /// Deselects every member under `path` (including sub-groups, even when collapsed).
    func deselectGroup(_ path: GroupPath, in snapshot: GroupedSnapshot) {
        let members = snapshot.memberIDs(for: path)
        guard !members.isEmpty else { return }
        select(selectedIDs.subtracting(members), focus: focusedID)
    }

    /// Toggles selection for all members under `path` (even when collapsed):
    /// if all members are selected, deselects them all; otherwise selects all.
    @discardableResult
    func toggleGroupSelection(_ path: GroupPath, in snapshot: GroupedSnapshot) -> GroupSelectionState {
        let members = snapshot.memberIDs(for: path)
        guard !members.isEmpty else { return .none }
        let memberSet = Set(members)
        if memberSet.isSubset(of: selectedIDs) {
            select(selectedIDs.subtracting(memberSet), focus: focusedID)
            return .none
        } else {
            select(selectedIDs.union(memberSet), focus: focusedID ?? members.first)
            return .all
        }
    }
}
