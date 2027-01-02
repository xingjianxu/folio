import Foundation

/// The array holds the manual order. A group is a view of that order, so
/// dissolving it never loses a reference or changes the relative positions.
struct SavedShelf: Identifiable, Codable, Equatable, Sendable {
    struct Group: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let name: String
    }

    struct Entry: Identifiable, Codable, Equatable, Sendable {
        enum Problem: String, Codable, Sendable {
            case unavailable, changed, denied

            var message: String {
                switch self {
                case .unavailable: "原项目暂时不可用。"
                case .changed: "原位置或项目身份已更改。"
                case .denied: "没有权限读取原项目。"
                }
            }
        }

        let id: UUID
        let name: String
        let source: SavedResource
        fileprivate(set) var groupID: UUID?
        fileprivate(set) var problem: Problem?

        fileprivate func check(_ current: FolioResource?) -> Problem? {
            guard let current else { return .unavailable }
            guard source.matches(current), identity(source.reference.id) == identity(current.id) else {
                return .changed
            }
            guard current.capabilities.read,
                  current.address.local.kind != .directory || current.capabilities.list else { return .denied }
            return nil
        }
    }

    let id: UUID
    let spaceID: UUID?
    var name: String
    private(set) var groups: [Group] = []
    private(set) var entries: [Entry] = []

    init(name: String, spaceID: UUID? = nil) {
        self.id = UUID()
        self.name = name
        self.spaceID = spaceID
    }

    func isVisible(in space: SpaceConfiguration?) -> Bool {
        spaceID == nil || spaceID == space?.id
    }

    func acceptsGroupName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "未分组" && !groups.contains { $0.name == trimmed }
    }

    @discardableResult
    mutating func addGroup(named name: String) throws -> UUID {
        guard acceptsGroupName(name) else { throw ShelfStore.Failure.invalidGroupName }
        let group = Group(id: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        groups.append(group)
        return group.id
    }

    mutating func removeGroup(_ id: UUID) throws {
        try checkGroup(id)
        groups.removeAll { $0.id == id }
        for index in entries.indices where entries[index].groupID == id {
            entries[index].groupID = nil
        }
    }

    /// Return one row ID per input, including duplicates already in another group.
    /// A repeated identity never changes the saved native address or row position.
    @discardableResult
    mutating func collect(_ resources: [FolioResource], into groupID: UUID? = nil) throws -> [UUID] {
        try checkGroup(groupID)
        var rows = Dictionary(uniqueKeysWithValues: entries.map { (identity($0.source.reference.id), $0.id) })
        let references = try resources.map(SavedResource.init)
        return zip(resources, references).map { resource, source in
            let key = identity(resource.id)
            if let existing = rows[key] { return existing }
            var entry = Entry(id: UUID(), name: resource.displayName, source: source, groupID: groupID)
            entry.problem = entry.check(resource)
            entries.append(entry)
            rows[key] = entry.id
            return entry.id
        }
    }

    /// Resolution always needs a fresh directory result. A persisted problem is
    /// only a hint for presentation and never authorizes access.
    mutating func resolve(_ id: UUID, current: FolioResource?) throws -> FolioResource? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw ShelfStore.Failure.missingEntry }
        let problem = entries[index].check(current)
        entries[index].problem = problem
        return problem == nil ? current : nil
    }

    mutating func move(_ id: UUID, into groupID: UUID?, before sibling: UUID? = nil) throws {
        try checkGroup(groupID)
        // Changing membership alone must not reorder a transfer or a new collection.
        let index: Int
        if let sibling {
            guard entries.contains(where: { $0.id == sibling && $0.groupID == groupID }) else {
                throw ShelfStore.Failure.missingEntry
            }
            index = try reorder(id, before: sibling)
        } else {
            guard let current = entries.firstIndex(where: { $0.id == id }) else { throw ShelfStore.Failure.missingEntry }
            index = current
        }
        entries[index].groupID = groupID
    }

    /// Reordering the flat list must preserve membership even when its
    /// immediate neighbors belong to other groups.
    @discardableResult
    mutating func reorder(_ id: UUID, before sibling: UUID? = nil) throws -> Int {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw ShelfStore.Failure.missingEntry }
        var destination = entries.endIndex
        if let sibling {
            guard let target = entries.firstIndex(where: { $0.id == sibling }) else {
                throw ShelfStore.Failure.missingEntry
            }
            destination = target
        }
        let entry = entries.remove(at: index)
        if destination > index { destination -= 1 }
        entries.insert(entry, at: destination)
        return destination
    }

    mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    mutating func clear() {
        entries.removeAll()
    }

    private func checkGroup(_ id: UUID?) throws {
        if let id, !groups.contains(where: { $0.id == id }) { throw ShelfStore.Failure.missingGroup }
    }

    func validate() throws {
        let ids = Set(groups.map(\.id))
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ids.count == groups.count,
              groups.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              Set(entries.map(\.id)).count == entries.count,
              Set(entries.map { identity($0.source.reference.id) }).count == entries.count,
              entries.allSatisfy({ $0.groupID.map(ids.contains) ?? true }) else {
            throw ShelfStore.Failure.invalidShelf
        }
    }
}

/// Opaque file keys compare byte-for-byte, including Unicode normalization.
private func identity(_ id: FolioResourceID) -> [Data] {
    [Data(id.source.instanceID.utf8), Data(id.source.sourceID.utf8), Data(id.objectID.utf8)]
}
