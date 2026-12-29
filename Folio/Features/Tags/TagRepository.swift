import Foundation

protocol TagRepository: AnyObject {
    var instanceID: String { get }

    func listTags() -> [TagRecord]
    func tag(id: TagID) -> TagRecord?
    func childTags(parentID: TagID?) throws -> [TagRecord]
    func subtreeTags(rootTagID: TagID, includeSelf: Bool) throws -> [TagRecord]

    @discardableResult
    func createTag(_ input: CreateTagInput) throws -> TagRecord
    @discardableResult
    func updateTag(id: TagID, _ input: UpdateTagInput) throws -> TagRecord
    @discardableResult
    func moveTag(id: TagID, toParent parentID: TagID?) throws -> TagRecord
    @discardableResult
    func deleteTag(id: TagID) throws -> Bool

    func tags(for itemKey: String) -> [TagRecord]
    func itemKeys(forTag tagID: TagID, includeDescendants: Bool) throws -> Set<String>

    @discardableResult
    func assignTags(_ tagIDs: [TagID], to itemKeys: [String], instanceID: String?) throws -> BatchTagEditResult
    @discardableResult
    func unassignTags(_ tagIDs: [TagID], from itemKeys: [String], instanceID: String?) throws -> BatchTagEditResult

    @discardableResult
    func mergeTags(_ input: MergeTagsInput) throws -> MergeTagsResult
    @discardableResult
    func splitTag(_ input: SplitTagInput) throws -> SplitTagResult
    @discardableResult
    func migrateAssignments(from sourceTagID: TagID, to targetTagID: TagID, itemKeys: [String]?) throws -> MigrateTagAssignmentsResult
    @discardableResult
    func refreshAllUsageCounts() -> [TagID: UInt64]

    func recentTagIDs(limit: Int) -> [TagID]
}

extension TagRepository {
    @discardableResult
    func assignTags(_ tagIDs: [TagID], to itemKeys: [String]) throws -> BatchTagEditResult {
        try assignTags(tagIDs, to: itemKeys, instanceID: nil)
    }

    @discardableResult
    func unassignTags(_ tagIDs: [TagID], from itemKeys: [String]) throws -> BatchTagEditResult {
        try unassignTags(tagIDs, from: itemKeys, instanceID: nil)
    }
}

/// Transactional in-memory implementation of `TagRepository` with rollback-on-error semantics.
/// Never reads or modifies Finder tags, extended attributes, or source files.
final class InMemoryTagRepository: TagRepository {
    private struct Snapshot {
        let tags: [TagID: TagRecord]
        let assignments: [TagID: Set<String>]
        let recentOrder: [TagID]
    }

    let instanceID: String
    private var tagsByID: [TagID: TagRecord] = [:]
    private var assignmentsByTag: [TagID: Set<String>] = [:] {
        didSet { tagsByItem = nil }
    }
    // Build once on demand after writes (including a transaction rollback).
    // Keep IDs so edits to a tag never leave a stale label in the list.
    private var tagsByItem: [String: [TagID]]?
    private var recentOrder: [TagID] = []
    private let clock: () -> Date

    /// Optional fault-injection hook for tests verifying rollback semantics.
    var failNextWrite: TagError?

    init(instanceID: String = "local", clock: @escaping () -> Date = Date.init) {
        self.instanceID = instanceID
        self.clock = clock
    }

    func listTags() -> [TagRecord] {
        tagsByID.values.sorted(by: Self.tagSortOrder)
    }

    func tag(id: TagID) -> TagRecord? {
        tagsByID[id]
    }

    func childTags(parentID: TagID?) throws -> [TagRecord] {
        if let parentID {
            try verifyTagOwner(parentID)
        }
        return tagsByID.values
            .filter { $0.parentID == parentID }
            .sorted(by: Self.tagSortOrder)
    }

    func subtreeTags(rootTagID: TagID, includeSelf: Bool) throws -> [TagRecord] {
        try verifyTagOwner(rootTagID)
        var result: [TagRecord] = []
        var visited: Set<TagID> = [rootTagID]
        var queue: [(TagID, Int)] = [(rootTagID, 0)]

        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            if (includeSelf || depth > 0), let record = tagsByID[current] {
                result.append(record)
            }
            let children = tagsByID.values
                .filter { $0.parentID == current }
                .sorted(by: Self.tagSortOrder)
            for child in children where visited.insert(child.id).inserted {
                queue.append((child.id, depth + 1))
            }
        }
        return result
    }

    @discardableResult
    func createTag(_ input: CreateTagInput) throws -> TagRecord {
        try withTransaction {
            let record = try createTagInTx(input, timestamp: clock())
            return record
        }
    }

    @discardableResult
    func updateTag(id: TagID, _ input: UpdateTagInput) throws -> TagRecord {
        try withTransaction {
            guard var current = try verifyTagOwner(id) else { throw TagError.tagNotFound(id) }
            if let name = input.name {
                current.name = try Self.validateName(name)
            }
            current.color = try Self.applyPatch(input.color, to: current.color, field: "color")
            current.icon = try Self.applyPatch(input.icon, to: current.icon, field: "icon")
            current.description = try Self.applyPatch(input.description, to: current.description, field: "description", allowEmpty: true)
            current.shortcut = try Self.applyPatch(input.shortcut, to: current.shortcut, field: "shortcut")
            if let aliases = input.aliases {
                current.aliases = try Self.normalizeAliases(aliases)
            }
            current.updatedAt = clock()
            tagsByID[id] = current
            return current
        }
    }

    @discardableResult
    func moveTag(id: TagID, toParent parentID: TagID?) throws -> TagRecord {
        try withTransaction {
            guard var current = try verifyTagOwner(id) else { throw TagError.tagNotFound(id) }
            if let parentID {
                guard try verifyTagOwner(parentID) != nil else { throw TagError.parentNotFound(parentID) }
                try checkNoCycle(moving: id, under: parentID)
            }
            if current.parentID == parentID { return current }
            current.parentID = parentID
            current.updatedAt = clock()
            tagsByID[id] = current
            return current
        }
    }

    @discardableResult
    func deleteTag(id: TagID) throws -> Bool {
        try withTransaction {
            guard let existing = tagsByID[id] else { return false }
            try verifyInstance(existing.instanceID)
            if tagsByID.values.contains(where: { $0.parentID == id }) {
                throw TagError.hasChildren
            }
            tagsByID.removeValue(forKey: id)
            assignmentsByTag.removeValue(forKey: id)
            recentOrder.removeAll { $0 == id }
            return true
        }
    }

    func tags(for itemKey: String) -> [TagRecord] {
        if tagsByItem == nil {
            var index: [String: [TagID]] = [:]
            for (id, members) in assignmentsByTag {
                for key in members { index[key, default: []].append(id) }
            }
            tagsByItem = index
        }
        guard let ids = tagsByItem?[itemKey] else { return [] }
        return ids.compactMap { tagsByID[$0] }.sorted(by: Self.tagSortOrder)
    }

    func itemKeys(forTag tagID: TagID, includeDescendants: Bool) throws -> Set<String> {
        let scope = try subtreeTags(rootTagID: tagID, includeSelf: true)
        if !includeDescendants {
            return assignmentsByTag[tagID] ?? []
        }
        var items: Set<String> = []
        for tag in scope {
            items.formUnion(assignmentsByTag[tag.id] ?? [])
        }
        return items
    }

    @discardableResult
    func assignTags(_ tagIDs: [TagID], to itemKeys: [String], instanceID: String?) throws -> BatchTagEditResult {
        try withTransaction {
            if let instanceID { try verifyInstance(instanceID) }
            let uniqueTags = Array(Set(tagIDs)).sorted()
            let uniqueItems = Array(Set(itemKeys)).sorted()
            guard !uniqueTags.isEmpty, !uniqueItems.isEmpty else { throw TagError.emptyBatch }
            for tagID in uniqueTags { try verifyTagOwner(tagID) }

            let timestamp = clock()
            var changed: UInt64 = 0
            var unchanged: UInt64 = 0
            var counts: [TagID: UInt64] = [:]

            for tagID in uniqueTags {
                var members = assignmentsByTag[tagID] ?? []
                var tagChanged = false
                for key in uniqueItems {
                    if members.insert(key).inserted {
                        changed += 1
                        tagChanged = true
                    } else {
                        unchanged += 1
                    }
                }
                assignmentsByTag[tagID] = members
                let count = UInt64(members.count)
                counts[tagID] = count
                if var record = tagsByID[tagID] {
                    record.usageCount = count
                    if tagChanged { record.updatedAt = timestamp }
                    tagsByID[tagID] = record
                }
                touchRecent(tagID)
            }
            return BatchTagEditResult(
                changedAssignments: changed,
                unchangedAssignments: unchanged,
                usageCounts: counts
            )
        }
    }

    @discardableResult
    func unassignTags(_ tagIDs: [TagID], from itemKeys: [String], instanceID: String?) throws -> BatchTagEditResult {
        try withTransaction {
            if let instanceID { try verifyInstance(instanceID) }
            let uniqueTags = Array(Set(tagIDs)).sorted()
            let uniqueItems = Array(Set(itemKeys)).sorted()
            guard !uniqueTags.isEmpty, !uniqueItems.isEmpty else { throw TagError.emptyBatch }
            for tagID in uniqueTags { try verifyTagOwner(tagID) }

            let timestamp = clock()
            var changed: UInt64 = 0
            var unchanged: UInt64 = 0
            var counts: [TagID: UInt64] = [:]

            for tagID in uniqueTags {
                var members = assignmentsByTag[tagID] ?? []
                var tagChanged = false
                for key in uniqueItems {
                    if members.remove(key) != nil {
                        changed += 1
                        tagChanged = true
                    } else {
                        unchanged += 1
                    }
                }
                assignmentsByTag[tagID] = members
                let count = UInt64(members.count)
                counts[tagID] = count
                if var record = tagsByID[tagID] {
                    record.usageCount = count
                    if tagChanged { record.updatedAt = timestamp }
                    tagsByID[tagID] = record
                }
            }
            return BatchTagEditResult(
                changedAssignments: changed,
                unchangedAssignments: unchanged,
                usageCounts: counts
            )
        }
    }

    @discardableResult
    func mergeTags(_ input: MergeTagsInput) throws -> MergeTagsResult {
        try withTransaction {
            let sources = Array(Set(input.sourceTagIDs)).filter { $0 != input.targetTagID }.sorted()
            guard !sources.isEmpty else { throw TagError.emptyBatch }
            guard var target = try verifyTagOwner(input.targetTagID) else {
                throw TagError.tagNotFound(input.targetTagID)
            }
            for sourceID in sources {
                try verifyTagOwner(sourceID)
            }
            let sourceSet = Set(sources)
            let nonSourceChildren = tagsByID.values
                .filter { tag in
                    guard let parentID = tag.parentID else { return false }
                    return sourceSet.contains(parentID) && !sourceSet.contains(tag.id) && tag.id != target.id
                }
                .sorted(by: Self.tagSortOrder)

            if input.childrenPolicy == .reject && !nonSourceChildren.isEmpty {
                throw TagError.hasChildren
            }

            // Lift target to nearest non-source ancestor when its parent is being merged.
            var cursor = target.parentID
            while let parentID = cursor, sourceSet.contains(parentID) {
                cursor = tagsByID[parentID]?.parentID
            }
            target.parentID = cursor
            tagsByID[target.id] = target

            var reparented: [TagID] = []
            if input.childrenPolicy == .reparentToTarget {
                for child in nonSourceChildren {
                    try checkNoCycle(moving: child.id, under: target.id)
                    var updated = child
                    updated.parentID = target.id
                    updated.updatedAt = clock()
                    tagsByID[child.id] = updated
                    reparented.append(child.id)
                }
            }

            var targetMembers = assignmentsByTag[target.id] ?? []
            var migrated: UInt64 = 0
            var deduplicated: UInt64 = 0
            var targetAliases = Set(target.aliases)
            var addedAliases: [String] = []

            for sourceID in sources {
                guard let source = tagsByID[sourceID] else { continue }
                for itemKey in (assignmentsByTag[sourceID] ?? []).sorted() {
                    if targetMembers.insert(itemKey).inserted {
                        migrated += 1
                    } else {
                        deduplicated += 1
                    }
                }
                var candidateAliases = source.aliases
                if input.addSourceNamesAsAliases {
                    candidateAliases.append(source.name)
                }
                for alias in candidateAliases where alias.caseInsensitiveCompare(target.name) != .orderedSame {
                    if targetAliases.insert(alias).inserted {
                        addedAliases.append(alias)
                    }
                }
            }

            assignmentsByTag[target.id] = targetMembers
            target.aliases = targetAliases.sorted()
            target.usageCount = UInt64(targetMembers.count)
            target.updatedAt = clock()
            tagsByID[target.id] = target

            for sourceID in sources {
                tagsByID.removeValue(forKey: sourceID)
                assignmentsByTag.removeValue(forKey: sourceID)
                recentOrder.removeAll { $0 == sourceID }
            }
            touchRecent(target.id)

            return MergeTagsResult(
                target: target,
                removedTagIDs: sources,
                migratedAssignments: migrated,
                deduplicatedAssignments: deduplicated,
                reparentedChildIDs: reparented,
                addedAliases: addedAliases.sorted()
            )
        }
    }

    @discardableResult
    func splitTag(_ input: SplitTagInput) throws -> SplitTagResult {
        try withTransaction {
            guard let source = try verifyTagOwner(input.sourceTagID) else {
                throw TagError.tagNotFound(input.sourceTagID)
            }
            guard !input.targets.isEmpty else { throw TagError.emptyBatch }
            if let reparentIndex = input.reparentChildrenTo, !input.targets.indices.contains(reparentIndex) {
                throw TagError.invalidOperation("子标签迁移目标索引无效。")
            }
            let sourceChildren = tagsByID.values.filter { $0.parentID == source.id }.sorted(by: Self.tagSortOrder)
            if input.removeSource && !sourceChildren.isEmpty && input.reparentChildrenTo == nil {
                throw TagError.hasChildren
            }

            let sourceMembers = assignmentsByTag[source.id] ?? []
            let timestamp = clock()
            var created: [TagRecord] = []
            var migrated: UInt64 = 0

            for spec in input.targets {
                var tagInput = spec.tag
                if spec.inheritSourceAliases {
                    tagInput.aliases = Array(Set(tagInput.aliases + source.aliases)).sorted()
                }
                var record = try createTagInTx(tagInput, timestamp: timestamp)
                let chosen: Set<String>
                if let explicit = spec.itemKeys {
                    chosen = Set(explicit).intersection(sourceMembers)
                } else {
                    chosen = sourceMembers
                }
                assignmentsByTag[record.id] = chosen
                record.usageCount = UInt64(chosen.count)
                tagsByID[record.id] = record
                migrated += UInt64(chosen.count)
                touchRecent(record.id)
                created.append(record)
            }

            var reparented: [TagID] = []
            if input.removeSource {
                if let reparentIndex = input.reparentChildrenTo {
                    let newParent = created[reparentIndex].id
                    for child in sourceChildren {
                        var updated = child
                        updated.parentID = newParent
                        updated.updatedAt = timestamp
                        tagsByID[child.id] = updated
                        reparented.append(child.id)
                    }
                }
                tagsByID.removeValue(forKey: source.id)
                assignmentsByTag.removeValue(forKey: source.id)
                recentOrder.removeAll { $0 == source.id }
            }

            return SplitTagResult(
                createdTags: created,
                sourceRemoved: input.removeSource,
                migratedAssignments: migrated,
                reparentedChildIDs: reparented
            )
        }
    }

    @discardableResult
    func migrateAssignments(from sourceTagID: TagID, to targetTagID: TagID, itemKeys: [String]?) throws -> MigrateTagAssignmentsResult {
        try withTransaction {
            guard sourceTagID != targetTagID else {
                throw TagError.invalidOperation("源标签和目标标签不能相同。")
            }
            guard var source = try verifyTagOwner(sourceTagID) else { throw TagError.tagNotFound(sourceTagID) }
            guard var target = try verifyTagOwner(targetTagID) else { throw TagError.tagNotFound(targetTagID) }

            var sourceMembers = assignmentsByTag[sourceTagID] ?? []
            var targetMembers = assignmentsByTag[targetTagID] ?? []

            let toMigrate: [String]
            if let explicit = itemKeys {
                let unique = Array(Set(explicit)).sorted()
                guard !unique.isEmpty else { throw TagError.emptyBatch }
                for key in unique where !sourceMembers.contains(key) {
                    throw TagError.assignmentNotFound(sourceTagID, key)
                }
                toMigrate = unique
            } else {
                toMigrate = sourceMembers.sorted()
            }

            var migrated: UInt64 = 0
            var deduplicated: UInt64 = 0
            for key in toMigrate {
                sourceMembers.remove(key)
                if targetMembers.insert(key).inserted {
                    migrated += 1
                } else {
                    deduplicated += 1
                }
            }

            let timestamp = clock()
            assignmentsByTag[sourceTagID] = sourceMembers
            assignmentsByTag[targetTagID] = targetMembers
            source.usageCount = UInt64(sourceMembers.count)
            target.usageCount = UInt64(targetMembers.count)
            source.updatedAt = timestamp
            target.updatedAt = timestamp
            tagsByID[sourceTagID] = source
            tagsByID[targetTagID] = target
            touchRecent(targetTagID)

            return MigrateTagAssignmentsResult(
                migratedAssignments: migrated,
                deduplicatedAssignments: deduplicated,
                removedSourceAssignments: UInt64(toMigrate.count),
                sourceUsageCount: source.usageCount,
                targetUsageCount: target.usageCount
            )
        }
    }

    @discardableResult
    func refreshAllUsageCounts() -> [TagID: UInt64] {
        var counts: [TagID: UInt64] = [:]
        for (id, var record) in tagsByID {
            let count = UInt64(assignmentsByTag[id]?.count ?? 0)
            record.usageCount = count
            tagsByID[id] = record
            counts[id] = count
        }
        return counts
    }

    func recentTagIDs(limit: Int) -> [TagID] {
        guard limit > 0 else { return [] }
        return Array(recentOrder.filter { tagsByID[$0] != nil }.prefix(limit))
    }

    // MARK: - Sample Fixture

    static func sampleFixture(instanceID: String = "local") -> InMemoryTagRepository {
        let repo = InMemoryTagRepository(instanceID: instanceID)
        let project = try! repo.createTag(CreateTagInput(
            name: "项目", color: TagColor.blue.rawValue, icon: "folder",
            aliases: ["project"], description: "项目资料总览"
        ))
        let design = try! repo.createTag(CreateTagInput(
            name: "设计", parentID: project.id, color: TagColor.purple.rawValue, icon: "paintbrush",
            aliases: ["design", "ui"], description: "视觉与界面设计稿", shortcut: "⌘1"
        ))
        let delivery = try! repo.createTag(CreateTagInput(
            name: "交付", parentID: project.id, color: TagColor.green.rawValue, icon: "checkmark.seal",
            aliases: ["delivery", "release"], description: "对外交付文档", shortcut: "⌘2"
        ))
        let pending = try! repo.createTag(CreateTagInput(
            name: "待处理", color: TagColor.orange.rawValue, icon: "tray",
            aliases: ["todo", "inbox"], description: "等待整理或确认", shortcut: "⌘3"
        ))
        let featured = try! repo.createTag(CreateTagInput(
            name: "精选", color: TagColor.yellow.rawValue, icon: "star.fill",
            aliases: ["pick", "favorite"], description: "重点素材"
        ))
        _ = try! repo.createTag(CreateTagInput(
            name: "归档", color: TagColor.gray.rawValue, icon: "archivebox",
            aliases: ["archive"], description: "历史参考资料"
        ))

        try! repo.assignTags([design.id, pending.id], to: ["notes"])
        try! repo.assignTags([delivery.id, pending.id], to: ["report"])
        try! repo.assignTags([design.id, featured.id], to: ["photo-2"])
        try! repo.assignTags([featured.id], to: ["photo-10", "travel-photo"])
        try! repo.assignTags([design.id, delivery.id], to: ["cover-draft"])
        return repo
    }

    // MARK: - Helpers

    private func withTransaction<T>(_ body: () throws -> T) throws -> T {
        let snapshot = Snapshot(tags: tagsByID, assignments: assignmentsByTag, recentOrder: recentOrder)
        if let injected = failNextWrite {
            failNextWrite = nil
            throw injected
        }
        do {
            return try body()
        } catch {
            tagsByID = snapshot.tags
            assignmentsByTag = snapshot.assignments
            recentOrder = snapshot.recentOrder
            throw error
        }
    }

    private func createTagInTx(_ input: CreateTagInput, timestamp: Date) throws -> TagRecord {
        if let requested = input.instanceID { try verifyInstance(requested) }
        let name = try Self.validateName(input.name)
        if let parentID = input.parentID {
            guard try verifyTagOwner(parentID) != nil else { throw TagError.parentNotFound(parentID) }
        }
        let color = try Self.validateOptional(input.color, field: "color")
        let icon = try Self.validateOptional(input.icon, field: "icon")
        let description = try Self.validateOptional(input.description, field: "description", allowEmpty: true)
        let shortcut = try Self.validateOptional(input.shortcut, field: "shortcut")
        let aliases = try Self.normalizeAliases(input.aliases)
        let record = TagRecord(
            id: .make(),
            instanceID: instanceID,
            parentID: input.parentID,
            name: name,
            color: color,
            icon: icon,
            aliases: aliases,
            description: description,
            shortcut: shortcut,
            usageCount: 0,
            createdAt: timestamp,
            updatedAt: timestamp
        )
        tagsByID[record.id] = record
        assignmentsByTag[record.id] = []
        return record
    }

    @discardableResult
    private func verifyTagOwner(_ id: TagID) throws -> TagRecord? {
        guard let record = tagsByID[id] else { throw TagError.tagNotFound(id) }
        try verifyInstance(record.instanceID)
        return record
    }

    private func verifyInstance(_ found: String) throws {
        guard found == instanceID else {
            throw TagError.crossInstanceReference(expected: instanceID, found: found)
        }
    }

    private func checkNoCycle(moving tagID: TagID, under newParentID: TagID) throws {
        var cursor: TagID? = newParentID
        var visited: Set<TagID> = []
        while let current = cursor {
            if current == tagID { throw TagError.cycleDetected }
            guard visited.insert(current).inserted else { throw TagError.cycleDetected }
            cursor = tagsByID[current]?.parentID
        }
    }

    private func touchRecent(_ tagID: TagID) {
        recentOrder.removeAll { $0 == tagID }
        recentOrder.insert(tagID, at: 0)
    }

    private static func validateName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { throw TagError.invalidName }
        return trimmed
    }

    private static func validateOptional(_ raw: String?, field: String, allowEmpty: Bool = false) throws -> String? {
        guard let raw else { return nil }
        guard !raw.contains("\0") else { throw TagError.invalidField(field) }
        if allowEmpty { return raw }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TagError.invalidField(field) }
        return trimmed
    }

    private static func applyPatch(
        _ patch: TagFieldPatch<String>,
        to current: String?,
        field: String,
        allowEmpty: Bool = false
    ) throws -> String? {
        switch patch {
        case .unchanged: current
        case .clear: nil
        case .set(let value): try validateOptional(value, field: field, allowEmpty: allowEmpty)
        }
    }

    private static func normalizeAliases(_ aliases: [String]) throws -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in aliases {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("\0") else {
                throw TagError.invalidField("aliases")
            }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func tagSortOrder(_ lhs: TagRecord, _ rhs: TagRecord) -> Bool {
        let comparison = lhs.name.localizedStandardCompare(rhs.name)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return lhs.id < rhs.id
    }
}
