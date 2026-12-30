import Foundation
import Observation

/// One store shared by all windows. Array order is authoritative among siblings.
@MainActor @Observable
final class FavoriteStore {
    static let shared = try? FavoriteStore()

    enum Failure: Error {
        case invalidTree, invalidTarget, missingEntry, unsupportedVersion
    }

    private struct Document: Codable {
        var version = 1
        var entries: [Favorite]
    }

    private let url: URL
    private(set) var entries: [Favorite]

    init(url: URL = FolioConfiguration.dataDirectory.appending(path: "favorites.json")) throws {
        self.url = url
        do {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
            guard document.version == 1 else { throw Failure.unsupportedVersion }
            // Drop obsolete separators in memory. Only a subsequent user edit rewrites the file.
            let favorites = document.entries.filter { $0.target != .separator }
            try Self.validate(favorites)
            entries = favorites
        } catch CocoaError.fileReadNoSuchFile {
            entries = []
        }
    }

    func children(of parentID: UUID? = nil) -> [Favorite] {
        entries.filter { $0.parentID == parentID }
    }

    func add(_ entry: Favorite, before sibling: UUID? = nil) throws {
        try insert(entry, before: sibling, in: entries)
    }

    private func insert(_ entry: Favorite, before sibling: UUID?, in existing: [Favorite]) throws {
        var next = existing
        if let sibling {
            guard let destination = next.firstIndex(where: { $0.id == sibling && $0.parentID == entry.parentID })
            else { throw Failure.missingEntry }
            next.insert(entry, at: destination)
        } else {
            next.append(entry)
        }
        try save(next)
    }

    func update(_ entry: Favorite) throws {
        var next = entries
        guard let index = next.firstIndex(where: { $0.id == entry.id }) else { throw Failure.missingEntry }
        next[index] = entry
        try save(next)
    }

    /// A nil sibling appends to the destination group.
    func move(_ id: UUID, into parentID: UUID?, before sibling: UUID? = nil) throws {
        var next = entries
        guard let index = next.firstIndex(where: { $0.id == id }) else { throw Failure.missingEntry }
        var entry = next.remove(at: index)
        entry.parentID = parentID
        try insert(entry, before: sibling, in: next)
    }

    func remove(_ id: UUID) throws {
        guard entries.contains(where: { $0.id == id }) else { throw Failure.missingEntry }
        let groups = Dictionary(grouping: entries, by: \.parentID)
        var pending = [id]
        var removed = Set<UUID>()
        while let next = pending.popLast() {
            removed.insert(next)
            pending += groups[next, default: []].map(\.id)
        }
        try save(entries.filter { !removed.contains($0.id) })
    }

    /// Resolve against a fresh directory result, including after restart. A denied
    /// or missing resource stays removable and can be retried later.
    func resolve(_ id: UUID, current: FolioResource?) throws -> FolioResource? {
        guard let entry = entries.first(where: { $0.id == id }) else { throw Failure.missingEntry }
        let allowed: Bool
        switch entry.target {
        case .location(let reference):
            allowed = current.map { reference.matches($0) && $0.capabilities.list } ?? false
        case .file(let reference), .application(let reference):
            allowed = current.map { reference.matches($0) && $0.capabilities.read } ?? false
        default:
            throw Failure.invalidTarget
        }
        try setUnavailable(!allowed, for: id)
        return allowed ? current : nil
    }

    func setUnavailable(_ unavailable: Bool, for id: UUID) throws {
        guard var entry = entries.first(where: { $0.id == id }) else { throw Failure.missingEntry }
        if entry.isUnavailable != unavailable {
            entry.isUnavailable = unavailable
            try update(entry)
        }
    }

    func resolveLocation(_ id: UUID, using client: any DirectoryClient) async throws -> BrowserLocation? {
        guard let entry = entries.first(where: { $0.id == id }),
              case let .location(reference) = entry.target else { throw Failure.invalidTarget }
        let location = BrowserLocation(reference.location)
        let query = DirectoryQuery(location: location, ascending: true, text: "", locate: false)
        let directory: BrowserDirectory
        do {
            directory = try await client.list(query)
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                _ = try resolve(id, current: nil)
            }
            throw error
        }
        try Task.checkCancellation()
        return try resolve(id, current: directory.resource) == nil ? nil : location
    }

    private func save(_ next: [Favorite]) throws {
        try Self.validate(next)
        let data = try JSONEncoder().encode(Document(entries: next))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        entries = next
    }

    private static func validate(_ entries: [Favorite]) throws {
        var byID: [UUID: Favorite] = [:]
        for entry in entries {
            guard byID.updateValue(entry, forKey: entry.id) == nil else { throw Failure.invalidTree }
            switch entry.target {
            case .separator: throw Failure.invalidTarget
            case .collection(let location, _):
                guard location.collectionID != nil else { throw Failure.invalidTarget }
            case .directoryView(let directory, _):
                guard directory.location.address.local.kind == .directory else { throw Failure.invalidTarget }
            case .url(let url):
                guard url.scheme != nil, !url.isFileURL, url.password == nil else { throw Failure.invalidTarget }
            case .command(let key):
                guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidTarget }
            default: break
            }
        }

        // Check untrusted documents as well as drag moves. Walk each chain once,
        // without recursing on the depth of user-created groups.
        var checked = Set<UUID>()
        for entry in entries where !checked.contains(entry.id) {
            var path = Set<UUID>()
            var node = entry
            while let parent = node.parentID {
                guard path.insert(node.id).inserted, let group = byID[parent], group.target == .group
                else { throw Failure.invalidTree }
                if checked.contains(parent) { break }
                node = group
            }
            checked.formUnion(path)
        }
    }
}

extension FavoriteStore {
    struct Row: Identifiable {
        let entry: Favorite
        let depth: Int
        var id: UUID { entry.id }
    }

    private func root(of entry: Favorite) -> Favorite {
        guard entry.parentID != nil else { return entry }
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        var root = entry
        while let parentID = root.parentID, let group = byID[parentID] { root = group }
        return root
    }

    func contains(_ entry: Favorite, in space: SpaceConfiguration) -> Bool {
        guard let current = entries.first(where: { $0.id == entry.id && $0.target == entry.target }) else { return false }
        return space.includesFavorite(root: root(of: current))
    }

    func sidebarRows(collapsed: Set<UUID>, space: SpaceConfiguration? = nil) -> [Row] {
        rows(at: .sidebar, collapsed: collapsed, space: space)
    }

    func rows(at placement: Favorite.Placement, collapsed: Set<UUID> = [],
              space: SpaceConfiguration? = nil) -> [Row] {
        let groups = Dictionary(grouping: entries, by: \.parentID)
        var pending = groups[nil, default: []].reversed().filter {
            $0.placements.contains(placement) && (space?.includesFavorite(root: $0) ?? true)
        }.map { Row(entry: $0, depth: 0) }
        var rows = [Row]()
        while let row = pending.popLast() {
            rows.append(row)
            guard row.entry.target == .group, !collapsed.contains(row.id) else { continue }
            for child in groups[row.id, default: []].reversed() {
                pending.append(Row(entry: child, depth: row.depth + 1))
            }
        }
        return rows
    }

    /// Save a mixed selection in one write, including only new roots visible in this space.
    func addToSidebar(_ resources: [FavoriteResource], in space: SpaceConfiguration) throws {
        var known = Set<FolioActionSource>()
        for entry in children() where entry.placements.contains(.sidebar) && space.includesFavorite(root: entry) {
            switch entry.target {
            case .location(let ref), .file(let ref): known.insert(ref.reference)
            default: break
            }
        }
        var additions: [Favorite] = []
        for resource in resources where known.insert(resource.saved.reference).inserted {
            let ref = resource.saved
            let target: Favorite.Target = ref.location.address.local.kind == .directory ? .location(ref) : .file(ref)
            var entry = Favorite(target, name: resource.name)
            entry.workspaceID = space.newFavoriteWorkspaceID
            additions.append(entry)
        }
        if !additions.isEmpty { try save(entries + additions) }
    }

    func drop(_ drag: FavoriteDrag, into parent: UUID?, before sibling: UUID? = nil,
              space: SpaceConfiguration? = nil, placement: Favorite.Placement = .sidebar) throws {
        switch drag {
        case .directory(let reference, let name):
            if parent == nil, sibling == nil, placement == .sidebar, let space {
                try addToSidebar([FavoriteResource(saved: reference, name: name)], in: space)
                return
            }
            let target = Favorite.Target.location(reference)
            guard !children(of: parent).contains(where: {
                $0.target == target && (parent != nil ||
                    ($0.placements.contains(placement) && (space?.includesFavorite(root: $0) ?? true)))
            }) else { return }
            var entry = Favorite(target, name: name, in: parent)
            if parent == nil {
                entry.workspaceID = space?.newFavoriteWorkspaceID
                entry.placements = [placement]
            }
            try add(entry, before: sibling)
        case .favorite(let id):
            guard id != sibling else { return }
            // Dragging between windows must not expose another space's private root.
            if let space {
                guard let entry = entries.first(where: { $0.id == id }) else { throw Failure.missingEntry }
                let root = root(of: entry)
                guard space.includesFavorite(root: root) else { throw Failure.invalidTree }
                if parent == nil, entry.parentID != nil || !root.placements.contains(placement) {
                    var promoted = entry
                    promoted.parentID = nil
                    promoted.workspaceID = root.workspaceID
                    promoted.placements = root.placements.union([placement])
                    try insert(promoted, before: sibling, in: entries.filter { $0.id != id })
                    return
                }
            }
            try move(id, into: parent, before: sibling)
        }
    }
}
