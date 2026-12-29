import Foundation
import Observation

/// Coordinates sidebar tag tree state, inspector mixed-selection editing,
/// keyboard completion, recent tags, drag-to-tag, and `#` navigation.
@MainActor @Observable
final class TagSession {
    // Only the sample browser has a repository for manual tags. Live tag rules
    // use the persistent local catalog.
    static let shared: TagSession? = FolioConfiguration.usesSamples
        ? TagSession(repository: InMemoryTagRepository.sampleFixture()) : nil

    let repository: any TagRepository
    var expandedIDs: Set<TagID>
    private(set) var activeFilter: TagFilter?
    var statusMessage: String?
    var errorMessage: String?
    private(set) var revision = 0 {
        didSet { refreshFilter() }
    }
    @ObservationIgnored private let browsers = NSHashTable<BrowserState>.weakObjects()
    private var matchingKeys: Set<String>?

    var instanceID: String { repository.instanceID }

    init(repository: any TagRepository, expandedIDs: Set<TagID>? = nil) {
        self.repository = repository
        if let expandedIDs {
            self.expandedIDs = expandedIDs
        } else {
            let parents = Set(repository.listTags().compactMap(\.parentID))
            self.expandedIDs = parents
        }
    }

    // MARK: - Item identity mapping

    nonisolated static func itemKey(for item: BrowserItem) -> String {
        if let resource = item.resource, !resource.id.objectID.isEmpty {
            return resource.id.objectID
        }
        return item.id
    }

    static func itemRef(for item: BrowserItem, instanceID: String) -> TagItemRef {
        let sourceInstance = item.resource?.id.source.instanceID
        let effectiveInstance = (sourceInstance?.isEmpty == false ? sourceInstance : nil) ?? instanceID
        let path: String?
        if let bytes = item.resource?.address.local.path, !bytes.isEmpty {
            path = String(data: bytes, encoding: .utf8)
        } else {
            path = nil
        }
        return TagItemRef(
            itemKey: itemKey(for: item),
            instanceID: effectiveInstance,
            displayName: item.name,
            sourcePath: path
        )
    }

    // MARK: - Tree & lookup

    var allTags: [TagRecord] {
        _ = revision
        return repository.listTags()
    }

    var activeTagRecord: TagRecord? {
        _ = revision
        guard let filter = activeFilter else { return nil }
        return repository.tag(id: filter.tagID)
    }

    func tags(for item: BrowserItem) -> [TagRecord] {
        _ = revision
        return repository.tags(for: Self.itemKey(for: item))
    }

    func tag(id: TagID) -> TagRecord? {
        _ = revision
        return repository.tag(id: id)
    }

    func hasChildren(_ tagID: TagID) -> Bool {
        _ = revision
        return repository.listTags().contains { $0.parentID == tagID }
    }

    func path(for tagID: TagID) -> String {
        _ = revision
        let tags = Dictionary(uniqueKeysWithValues: repository.listTags().map { ($0.id, $0) })
        var parts: [String] = []
        var cursor: TagID? = tagID
        var visited: Set<TagID> = []
        while let current = cursor, let record = tags[current], visited.insert(current).inserted {
            parts.append(record.name)
            cursor = record.parentID
        }
        return parts.reversed().joined(separator: "/")
    }

    func subtreeUsageCount(for tagID: TagID) -> UInt64 {
        _ = revision
        guard let items = try? repository.itemKeys(forTag: tagID, includeDescendants: true) else {
            return repository.tag(id: tagID)?.usageCount ?? 0
        }
        return UInt64(items.count)
    }

    func treeRows() -> [TagTreeRow] {
        _ = revision
        let tags = repository.listTags()
        let byParent = Dictionary(grouping: tags, by: \.parentID)
        var rows: [TagTreeRow] = []

        func append(parentID: TagID?, depth: Int, trail: [String], visited: inout Set<TagID>) {
            let children = (byParent[parentID] ?? []).sorted { lhs, rhs in
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                return cmp != .orderedSame ? cmp == .orderedAscending : lhs.id < rhs.id
            }
            for tag in children where visited.insert(tag.id).inserted {
                let kids = byParent[tag.id] ?? []
                let isExpanded = expandedIDs.contains(tag.id)
                let nextTrail = trail + [tag.name]
                let subtreeCount = (try? repository.itemKeys(forTag: tag.id, includeDescendants: true).count)
                    .map(UInt64.init) ?? tag.usageCount
                rows.append(TagTreeRow(
                    tag: tag,
                    depth: depth,
                    hasChildren: !kids.isEmpty,
                    isExpanded: isExpanded,
                    subtreeUsageCount: subtreeCount,
                    path: nextTrail.joined(separator: "/")
                ))
                if !kids.isEmpty && isExpanded {
                    append(parentID: tag.id, depth: depth + 1, trail: nextTrail, visited: &visited)
                }
            }
        }

        var visited: Set<TagID> = []
        append(parentID: nil, depth: 0, trail: [], visited: &visited)
        return rows
    }

    func toggleExpanded(_ tagID: TagID) {
        if expandedIDs.contains(tagID) {
            expandedIDs.remove(tagID)
        } else {
            expandedIDs.insert(tagID)
        }
    }

    // MARK: - Tag CRUD

    @discardableResult
    func createTag(_ input: CreateTagInput) throws -> TagRecord {
        let created = try repository.createTag(input)
        if let parentID = created.parentID {
            expandedIDs.insert(parentID)
        }
        errorMessage = nil
        revision += 1
        return created
    }

    @discardableResult
    func updateTag(id: TagID, _ input: UpdateTagInput) throws -> TagRecord {
        let updated = try repository.updateTag(id: id, input)
        errorMessage = nil
        revision += 1
        return updated
    }

    @discardableResult
    func moveTag(id: TagID, toParent parentID: TagID?) throws -> TagRecord {
        let moved = try repository.moveTag(id: id, toParent: parentID)
        if let parentID { expandedIDs.insert(parentID) }
        errorMessage = nil
        revision += 1
        return moved
    }

    @discardableResult
    func deleteTag(id: TagID) throws -> Bool {
        let deleted = try repository.deleteTag(id: id)
        if deleted && activeFilter?.tagID == id {
            activeFilter = nil
        }
        expandedIDs.remove(id)
        errorMessage = nil
        revision += 1
        return deleted
    }

    // MARK: - Mixed-selection editing

    func selectionState(for tagID: TagID, in items: [TagItemRef]) -> TagSelectionState {
        _ = revision
        guard !items.isEmpty else { return .off }
        var matched = 0
        for item in items {
            if repository.tags(for: item.itemKey).contains(where: { $0.id == tagID }) {
                matched += 1
            }
        }
        if matched == 0 { return .off }
        if matched == items.count { return .on }
        return .mixed
    }

    /// Returns all tags assigned to at least one item in `items` with their tristate status.
    func assignedTagStates(for items: [TagItemRef]) -> [(tag: TagRecord, state: TagSelectionState)] {
        _ = revision
        guard !items.isEmpty else { return [] }
        var counts: [TagID: Int] = [:]
        var records: [TagID: TagRecord] = [:]
        let uniqueKeys = Set(items.map(\.itemKey))
        for key in uniqueKeys {
            for tag in repository.tags(for: key) {
                counts[tag.id, default: 0] += 1
                records[tag.id] = tag
            }
        }
        return counts.compactMap { tagID, count in
            guard let record = records[tagID] else { return nil }
            let state: TagSelectionState = count == uniqueKeys.count ? .on : .mixed
            return (record, state)
        }
        .sorted { lhs, rhs in
            let cmp = lhs.tag.name.localizedStandardCompare(rhs.tag.name)
            return cmp != .orderedSame ? cmp == .orderedAscending : lhs.tag.id < rhs.tag.id
        }
    }

    /// Explicitly toggles ONLY `tagID` across `items`:
    /// - `.off` or `.mixed` → adds `tagID` to every item in `items`
    /// - `.on` → removes `tagID` from every item in `items`
    /// Every other tag on every selected item remains untouched.
    @discardableResult
    func toggleTag(_ tagID: TagID, for items: [TagItemRef]) throws -> BatchTagEditResult {
        guard !items.isEmpty else { throw TagError.emptyBatch }
        let state = selectionState(for: tagID, in: items)
        let result: BatchTagEditResult
        if state.nextToggleAdds {
            result = try assign([tagID], to: items)
        } else {
            result = try unassign([tagID], from: items)
        }
        return result
    }

    @discardableResult
    func assign(_ tagIDs: [TagID], to items: [TagItemRef]) throws -> BatchTagEditResult {
        try validateSingleInstance(items)
        let result = try repository.assignTags(tagIDs, to: items.map(\.itemKey), instanceID: items.first?.instanceID)
        errorMessage = nil
        revision += 1
        return result
    }

    @discardableResult
    func unassign(_ tagIDs: [TagID], from items: [TagItemRef]) throws -> BatchTagEditResult {
        try validateSingleInstance(items)
        let result = try repository.unassignTags(tagIDs, from: items.map(\.itemKey), instanceID: items.first?.instanceID)
        errorMessage = nil
        revision += 1
        return result
    }

    // MARK: - Drag-to-tag

    /// Tags dropped items without moving, copying, or deleting source files.
    @discardableResult
    func drop(_ payload: TagDragPayload, onto tagID: TagID) -> Bool {
        guard let target = repository.tag(id: tagID) else {
            errorMessage = TagError.tagNotFound(tagID).localizedDescription
            return false
        }
        do {
            guard payload.instanceID == instanceID else {
                throw TagError.crossInstanceReference(expected: instanceID, found: payload.instanceID)
            }
            let result = try assign([tagID], to: payload.items)
            let count = Set(payload.items.map(\.itemKey)).count
            if result.changedAssignments > 0 {
                statusMessage = "已将 \(count) 项添加到「\(target.name)」，原件留在原目录"
            } else {
                statusMessage = "所选 \(count) 项已带有「\(target.name)」，原件留在原目录"
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Completion & recency

    func recentTags(limit: Int = 5) -> [TagRecord] {
        _ = revision
        return repository.recentTagIDs(limit: limit).compactMap { repository.tag(id: $0) }
    }

    func frequentTags(limit: Int = 5) -> [TagRecord] {
        _ = revision
        guard limit > 0 else { return [] }
        return repository.listTags()
            .filter { $0.usageCount > 0 }
            .sorted { lhs, rhs in
                if lhs.usageCount != rhs.usageCount { return lhs.usageCount > rhs.usageCount }
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                return cmp != .orderedSame ? cmp == .orderedAscending : lhs.id < rhs.id
            }
            .prefix(limit)
            .map { $0 }
    }

    func suggestions(for query: String) -> [TagNavigationMatch] {
        _ = revision
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmed
        let tags = repository.listTags()

        if normalized.isEmpty {
            let recents = repository.recentTagIDs(limit: tags.count)
            let recentRank = Dictionary(uniqueKeysWithValues: recents.enumerated().map { ($1, $0) })
            return tags.sorted { lhs, rhs in
                let lr = recentRank[lhs.id] ?? Int.max
                let rr = recentRank[rhs.id] ?? Int.max
                if lr != rr { return lr < rr }
                if lhs.usageCount != rhs.usageCount { return lhs.usageCount > rhs.usageCount }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }.map { TagNavigationMatch(tag: $0, path: path(for: $0.id), matchedAlias: nil) }
        }

        let needle = normalized.lowercased()
        var scored: [(rank: Int, match: TagNavigationMatch)] = []
        for tag in tags {
            let tagPath = path(for: tag.id)
            let lowerName = tag.name.lowercased()
            let lowerPath = tagPath.lowercased()
            if lowerName == needle {
                scored.append((0, TagNavigationMatch(tag: tag, path: tagPath, matchedAlias: nil)))
            } else if let alias = tag.aliases.first(where: { $0.lowercased() == needle }) {
                scored.append((1, TagNavigationMatch(tag: tag, path: tagPath, matchedAlias: alias)))
            } else if lowerName.hasPrefix(needle) {
                scored.append((2, TagNavigationMatch(tag: tag, path: tagPath, matchedAlias: nil)))
            } else if let alias = tag.aliases.first(where: { $0.lowercased().hasPrefix(needle) }) {
                scored.append((3, TagNavigationMatch(tag: tag, path: tagPath, matchedAlias: alias)))
            } else if tag.name.localizedStandardContains(normalized) {
                scored.append((4, TagNavigationMatch(tag: tag, path: tagPath, matchedAlias: nil)))
            } else if let alias = tag.aliases.first(where: { $0.localizedStandardContains(normalized) }) {
                scored.append((5, TagNavigationMatch(tag: tag, path: tagPath, matchedAlias: alias)))
            } else if lowerPath.contains(needle) {
                scored.append((6, TagNavigationMatch(tag: tag, path: tagPath, matchedAlias: nil)))
            }
        }
        return scored.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.match.tag.usageCount != rhs.match.tag.usageCount {
                return lhs.match.tag.usageCount > rhs.match.tag.usageCount
            }
            return lhs.match.tag.name.localizedStandardCompare(rhs.match.tag.name) == .orderedAscending
        }.map(\.match)
    }

    // MARK: - `#` Navigation

    /// Returns `nil` when `query` does not use the `#` navigation prefix.
    /// Mirrors `SpaceSwitcher.matches(_:)` for `@` workspace switching.
    func matchesNavigation(_ query: String) -> [TagNavigationMatch]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        return suggestions(for: trimmed)
    }

    func navigate(to tagID: TagID, includeDescendants: Bool = true) {
        guard repository.tag(id: tagID) != nil else { return }
        activeFilter = TagFilter(tagID: tagID, includeDescendants: includeDescendants)
        errorMessage = nil
        revision += 1
    }

    func toggleIncludeDescendants() {
        guard var filter = activeFilter else { return }
        filter.includeDescendants.toggle()
        activeFilter = filter
        revision += 1
    }

    func clearFilter() {
        activeFilter = nil
        revision += 1
    }

    // Update the list and selection together, before the next command can run.
    // A shared sample session can have multiple panes and neighbouring columns.
    func attach(_ browser: BrowserState) {
        guard !browser.isLive else { return }
        browsers.add(browser)
        browser.applyTagFilter(matchingKeys)
    }

    private func refreshFilter() {
        let keys = activeFilter.map { filter in
            (try? repository.itemKeys(forTag: filter.tagID, includeDescendants: filter.includeDescendants)) ?? []
        }
        guard keys != matchingKeys else { return }
        matchingKeys = keys
        for browser in browsers.allObjects { browser.applyTagFilter(keys) }
    }

    private func validateSingleInstance(_ items: [TagItemRef]) throws {
        for item in items where item.instanceID != instanceID {
            throw TagError.crossInstanceReference(expected: instanceID, found: item.instanceID)
        }
    }
}
