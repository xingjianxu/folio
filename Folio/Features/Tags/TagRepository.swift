import Foundation

/// Never reads or modifies Finder tags, extended attributes, or source files.
final class InMemoryTagRepository {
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

    @discardableResult
    func createTag(_ input: CreateTagInput) throws -> TagRecord {
        try withTransaction {
            try createTagInTx(input, timestamp: clock())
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
        try verifyTagOwner(tagID)
        var items = assignmentsByTag[tagID] ?? []
        if includeDescendants {
            var pending = [tagID]
            while let parent = pending.popLast() {
                for tag in tagsByID.values where tag.parentID == parent {
                    items.formUnion(assignmentsByTag[tag.id] ?? [])
                    pending.append(tag.id)
                }
            }
        }
        return items
    }

    @discardableResult
    func assignTags(_ tagIDs: [TagID], to itemKeys: [String], instanceID: String? = nil) throws -> BatchTagEditResult {
        try editTags(tagIDs, items: itemKeys, instanceID: instanceID, adding: true)
    }

    @discardableResult
    func unassignTags(_ tagIDs: [TagID], from itemKeys: [String], instanceID: String? = nil) throws -> BatchTagEditResult {
        try editTags(tagIDs, items: itemKeys, instanceID: instanceID, adding: false)
    }

    private func editTags(_ tagIDs: [TagID], items itemKeys: [String], instanceID: String?,
                          adding: Bool) throws -> BatchTagEditResult {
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
                    let modified = adding ? members.insert(key).inserted : members.remove(key) != nil
                    if modified {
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
                if adding { touchRecent(tagID) }
            }
            return BatchTagEditResult(
                changedAssignments: changed,
                unchangedAssignments: unchanged,
                usageCounts: counts
            )
        }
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
            try verifyTagOwner(parentID)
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

    private func verifyTagOwner(_ id: TagID) throws {
        guard let record = tagsByID[id] else { throw TagError.tagNotFound(id) }
        try verifyInstance(record.instanceID)
    }

    private func verifyInstance(_ found: String) throws {
        guard found == instanceID else {
            throw TagError.crossInstanceReference(expected: instanceID, found: found)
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
