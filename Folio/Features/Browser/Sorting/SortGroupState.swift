import SwiftUI

private extension Array where Element: Identifiable, Element.ID == UUID {
    func moving(fromOffsets source: IndexSet, toOffset destination: Int) -> Self? {
        let valid = source.intersection(IndexSet(integersIn: indices))
        guard !valid.isEmpty else { return nil }
        var next = self
        next.move(fromOffsets: valid, toOffset: Swift.max(0, Swift.min(count, destination)))
        return next
    }

    func swapping(id: UUID, by delta: Int) -> Self? {
        guard delta != 0, let index = firstIndex(where: { $0.id == id }),
              delta >= -index, delta < count - index else { return nil }
        var next = self
        next.swapAt(index, index + delta)
        return next
    }

    func updating(id: UUID, _ update: (inout Element) -> Void) -> Self? {
        guard let index = firstIndex(where: { $0.id == id }) else { return nil }
        var next = self
        update(&next[index])
        return next
    }
}

extension BrowserState {
    // MARK: - Sort Priority Chain Controls

    /// Quick click on a column header: toggles direction when already primary,
    /// otherwise promotes this column key to the top of the chain without
    /// touching filters, grouping, or collapsed group states.
    func sortByColumn(_ key: SortKey, defaultDirection: SortDirection = .asc) {
        var next = sortSpec
        if let first = next.keys.first, first.key.matchesColumnID != nil,
           first.key.matchesColumnID == key.matchesColumnID {
            next.keys[0].direction = first.direction.reversed
        } else {
            next.keys.removeAll {
                if let col = key.matchesColumnID { return $0.key.matchesColumnID == col }
                return $0.key == key
            }
            let entry = SortKeySpec(key: key, direction: defaultDirection, nulls: key == .accessed ? .last : nil)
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
        guard key != .manual || collectionID != nil else { return }
        var next = sortSpec
        next.keys = [SortKeySpec(key: key, direction: direction)]
        sortSpec = next
    }

    func addSortKey(_ key: SortKey, direction: SortDirection = .asc) {
        guard key != .manual || collectionID != nil, sortSpec.keys.count < SortSpec.maxKeys else { return }
        var next = sortSpec
        next.keys.append(SortKeySpec(key: key, direction: direction))
        sortSpec = next
    }

    func removeSortKey(id: UUID) {
        var next = sortSpec
        next.keys.removeAll { $0.id == id }
        if next.keys.isEmpty {
            next.keys = SortSpec.default.keys
        }
        sortSpec = next
    }

    func moveSortKeys(fromOffsets source: IndexSet, toOffset destination: Int) {
        if let next = sortSpec.keys.moving(fromOffsets: source, toOffset: destination) {
            sortSpec.keys = next
        }
    }

    @discardableResult
    func moveSortKey(id: UUID, by delta: Int) -> Bool {
        guard let next = sortSpec.keys.swapping(id: id, by: delta) else { return false }
        sortSpec.keys = next
        return true
    }

    func toggleSortKeyDirection(id: UUID) {
        if let next = sortSpec.keys.updating(id: id, { $0.direction = $0.direction.reversed }) {
            sortSpec.keys = next
        }
    }

    func setSortKeyNullPlacement(id: UUID, nulls: NullPlacement?) {
        if let next = sortSpec.keys.updating(id: id, { $0.nulls = nulls }) {
            sortSpec.keys = next
        }
    }

    func updateSortKey(id: UUID, _ update: (inout SortKey) -> Void) {
        if let next = sortSpec.keys.updating(id: id, { update(&$0.key) }) {
            sortSpec.keys = next
        }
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

    /// Snapshots a fresh deterministic random seed and activates random sorting
    /// without altering filters or group state.
    func reshuffleRandomSort(seed: UInt64 = SortCollation.generateRandomSeed()) {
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

    /// Resets the default sort without clearing filters,
    /// groups, or collapsed group states.
    func resetSortSpec() {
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
        if let next = groupSpec.levels.moving(fromOffsets: source, toOffset: destination) {
            groupSpec.levels = next
        }
    }

    @discardableResult
    func moveGroupLevel(id: UUID, by delta: Int) -> Bool {
        guard let next = groupSpec.levels.swapping(id: id, by: delta) else { return false }
        groupSpec.levels = next
        return true
    }

    func toggleGroupLevelDirection(id: UUID) {
        if let next = groupSpec.levels.updating(id: id, { $0.direction = $0.direction.reversed }) {
            groupSpec.levels = next
        }
    }

    func setGroupLevelNullPlacement(id: UUID, nulls: NullPlacement?) {
        if let next = groupSpec.levels.updating(id: id, { $0.nulls = nulls }) {
            groupSpec.levels = next
        }
    }

    func updateGroupLevel(id: UUID, _ update: (inout GroupKey) -> Void) {
        if let next = groupSpec.levels.updating(id: id, { update(&$0.key) }) {
            groupSpec.levels = next
        }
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
        let target = snapshot ?? groupedSnapshot(forVisibleItems: visibleItems)
        for path in target.allGroupPaths {
            collapsedGroupPaths.insert(path)
        }
    }

    func expandAllGroups() {
        collapsedGroupPaths.removeAll()
    }

    /// Filtering and tag enrichment preserve the order of locally sorted rows.
    func groupedSnapshot(forVisibleItems items: [BrowserItem]) -> GroupedSnapshot {
        let currentListing = listing
        let local = sortsItemsLocally
        let outline = outlineActive
        let group = groupSpec
        let sort = itemSortSpec
        let listingID = ObjectIdentifier(currentListing)
        let revision = currentListing.snapshotRevision
        if let cached = groupedSnapshotCache,
           cached.listingID == listingID,
           cached.snapshotRevision == revision,
           cached.groupSpec == group,
           cached.sortSpec == sort,
           cached.sortsItemsLocally == local,
           cached.outlineActive == outline,
           BrowserState.hasSameArrayStorage(items, cached.sourceItems) {
            return cached.snapshot
        }
        let snapshot = local && !outline
            ? GroupedSnapshot.build(orderedItems: items, groupSpec: group, sortSpec: sort)
            : groupedSnapshot(for: items)
        #if DEBUG
        groupedSnapshotComputeCount += 1
        #endif
        groupedSnapshotCache = GroupedSnapshotCache(
            listingID: listingID,
            snapshotRevision: revision,
            groupSpec: group,
            sortSpec: sort,
            sortsItemsLocally: local,
            outlineActive: outline,
            sourceItems: items,
            snapshot: snapshot,
            visibleRowsCache: nil
        )
        return snapshot
    }

    func visibleGroupedRows(for snapshot: GroupedSnapshot) -> [GroupedBrowserRow] {
        let collapsed = collapsedGroupPaths
        if let cached = groupedSnapshotCache,
           cached.groupSpec == snapshot.groupSpec,
           cached.sortSpec == snapshot.sortSpec,
           BrowserState.hasSameArrayStorage(snapshot.orderedItems, cached.snapshot.orderedItems) {
            if let rowsCache = cached.visibleRowsCache, rowsCache.collapsed == collapsed {
                return rowsCache.rows
            }
            let rows = snapshot.visibleRows(collapsedPaths: collapsed)
            groupedSnapshotCache?.visibleRowsCache = (collapsed, rows)
            return rows
        }
        return snapshot.visibleRows(collapsedPaths: collapsed)
    }

    @MainActor
    func tagEnrichedVisibleItems(using tags: TagSession?) -> [BrowserItem] {
        let items = visibleItems
        guard let tags, groupSpec.levels.contains(where: {
            if case .tag = $0.key { return true }
            return false
        }) else { return items }
        let revision = tags.revision
        if let cached = tagEnrichedItemsCache,
           cached.tagRevision == revision,
           BrowserState.hasSameArrayStorage(items, cached.source) {
            return cached.items
        }
        let enriched = items.map { item in
            guard item.tagIDs == nil else { return item }
            var copy = item
            let names = tags.tags(for: item).map(\.name)
            copy.tagIDs = names.isEmpty ? nil : names
            return copy
        }
        tagEnrichedItemsCache = (items, revision, enriched)
        return enriched
    }

    func recentFilesGroupedSnapshot(items: [BrowserItem], now: Date) -> GroupedSnapshot {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: now)
        let zone = calendar.timeZone
        let id = ObjectIdentifier(listing)
        if let cached = recentFilesSnapshotCache,
           cached.listingID == id,
           cached.dayStart == dayStart,
           cached.timeZone == zone,
           BrowserState.hasSameArrayStorage(items, cached.source) {
            return cached.snapshot
        }
        let snapshot = GroupedSnapshot.recentFiles(items, now: now, calendar: calendar)
        recentFilesSnapshotCache = (id, items, dayStart, zone, snapshot)
        return snapshot
    }

    func groupedSnapshot(for items: [BrowserItem]) -> GroupedSnapshot {
        let sort = itemSortSpec
        let ordered = sort.apply(to: items, manualOrder: manualOrder)
        return GroupedSnapshot.build(orderedItems: ordered, groupSpec: groupSpec, sortSpec: sort)
    }

    func groupSelectionState(for path: GroupPath, in snapshot: GroupedSnapshot) -> GroupSelectionState {
        snapshot.selectionState(for: path, selectedIDs: selectedIDs)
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
