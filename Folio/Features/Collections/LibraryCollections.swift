import Foundation

extension Catalog {
    func matches(_ album: Album, id: String) -> Bool {
        guard album.record.hasPredicateJson, let file = files[id], !file.pending,
              let rule = try? LibraryRule(album.record.predicateJson) else { return false }
        return rule.matches(file, tags: tags)
    }

    func isMember(_ id: String, of albumID: String) -> Bool {
        guard let album = albums.first(where: { $0.record.id == albumID }), !album.excluded.contains(id) else { return false }
        return album.manual.contains(id) || matches(album, id: id)
    }

    func isVisible(_ scope: AttributeScope, for id: String) -> Bool {
        guard case let .collectionMember(albumID) = scope else { return true }
        return isMember(id, of: albumID)
    }

    func members(of album: Album) -> [FolioCollectionEntry] {
        let rule = try? LibraryRule(album.record.predicateJson)
        let manual = Set(album.manual)
        let matching = Set(rule.map { rule in
            files.compactMap { id, file in
                !file.pending && rule.matches(file, tags: tags) ? id : nil
            }
        } ?? [])
        let extra = matching.subtracting(manual).sorted {
            let a = files[$0]?.resource.displayName ?? ""
            let b = files[$1]?.resource.displayName ?? ""
            let order = a.localizedStandardCompare(b)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
        let ids = (album.manual + extra).filter { !album.excluded.contains($0) }
        return ids.map { id in
            FolioCollectionEntry.with {
                $0.folioID = id
                $0.name = files[id]?.resource.displayName ?? ""
                if let current = current(id) { $0.resource = current }
                $0.origin = matching.contains(id) ? (manual.contains(id) ? .both : .dynamic) : .manual
                $0.pinned = album.pinned.contains(id)
            }
        }
    }
}

extension FileInformation {
    func pinnedMembers(in id: String) -> Set<String> {
        catalog.albums.first { $0.record.id == id }?.pinned ?? []
    }

    func collections(in workspace: UUID) throws -> [FolioCollectionRecord] {
        try open()
        return catalog.albums.filter { $0.workspace == nil || $0.workspace == workspace.uuidString }.map(\.record)
    }

    func collection(_ id: String) throws -> CollectionContents {
        try open()
        guard let album = catalog.albums.first(where: { $0.record.id == id }) else { throw InformationError.unavailable }
        var result = CollectionContents()
        result.collection = album.record
        result.members = catalog.members(of: album)
        result.exclusions = album.excluded.sorted().map { id in
            FolioCollectionEntry.with {
                $0.folioID = id
                $0.name = catalog.files[id]?.resource.displayName ?? ""
                if let current = catalog.current(id) { $0.resource = current }
                $0.origin = .dynamic
            }
        }
        return result
    }

    func edit(_ edit: CollectionEdit, id: String) throws -> String {
        try change { state in
            func name(_ text: String) throws -> String {
                let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, title.utf8.count <= 256, !title.utf8.contains(0) else { throw InformationError.invalid }
                return title
            }

            func add(_ files: [FolioActionSource], to album: inout Album) throws {
                for reference in files {
                    let key = state.identify(try resource(reference))
                    album.excluded.remove(key)
                    if !album.manual.contains(key) { album.manual.append(key) }
                }
            }

            func create(_ input: CollectionEdit.Create, files: [FolioActionSource]) throws -> String {
                guard id.isEmpty else { throw InformationError.invalid }
                var record = FolioCollectionRecord()
                record.id = Catalog.id()
                record.name = try name(input.name)
                if input.hasParentID {
                    guard state.albums.contains(where: { $0.record.id == input.parentID }) else { throw InformationError.unavailable }
                    record.parentID = input.parentID
                }
                if input.hasPredicateJson {
                    _ = try LibraryRule(input.predicateJson)
                    record.predicateJson = input.predicateJson
                }
                var album = Album(record: record, workspace: input.hasWorkspaceID ? input.workspaceID : nil)
                try add(files, to: &album)
                state.albums.append(album)
                return record.id
            }

            switch edit {
            case let .create(input): return try create(input, files: [])
            case let .createWithReferences(input): return try create(input.collection, files: input.files)
            default: break
            }
            guard let i = state.albums.firstIndex(where: { $0.record.id == id }) else { throw InformationError.unavailable }
            var album = state.albums[i]
            switch edit {
            case .rename(let title): album.record.name = try name(title)
            case .rule(let input):
                if input.hasPredicateJson {
                    _ = try LibraryRule(input.predicateJson)
                    album.record.predicateJson = input.predicateJson
                } else { album.record.clearPredicateJson() }
            case .add(let references): try add(references.files, to: &album)
            case .member(let input):
                let key = input.folioID
                guard input.action == .restore || state.isMember(key, of: id) else { throw InformationError.unavailable }
                switch input.action {
                case .remove:
                    album.manual.removeAll { $0 == key }
                    album.pinned.remove(key)
                    if state.matches(album, id: key) { album.excluded.insert(key) }
                    state.files[key]?.fields.removeAll { $0.scope == .collectionMember(collectionID: id) }
                case .restore: album.excluded.remove(key)
                case .pin: album.pinned.insert(key)
                case .unpin: album.pinned.remove(key)
                default: throw InformationError.invalid
                }
            case .move(let input):
                if input.hasID {
                    var visited: Set<String> = [id]
                    var next: String? = input.id
                    while let parent = next {
                        guard visited.insert(parent).inserted else { throw DirectoryFailure("不能将集合移动到自己的子集合中。") }
                        guard let found = state.albums.first(where: { $0.record.id == parent }) else { throw InformationError.unavailable }
                        next = found.record.hasParentID ? found.record.parentID : nil
                    }
                    album.record.parentID = input.id
                } else { album.record.clearParentID() }
            case .delete(true):
                guard !state.albums.contains(where: { $0.record.parentID == id }) else { throw DirectoryFailure("请先移动或删除子集合。") }
                state.albums.remove(at: i)
                state.definitions.removeAll { $0.scope == .collectionMember(collectionID: id) }
                for key in state.files.keys { state.files[key]?.fields.removeAll { $0.scope == .collectionMember(collectionID: id) } }
                return id
            default: throw InformationError.invalid
            }
            state.albums[i] = album
            return id
        }
    }
}

extension FileInformation {
    /// Validate membership again inside the same transaction as the batch edit.
    func setPinned(_ pinned: Bool, members: [FolioCollectionEntry], in id: String) throws -> Set<String> {
        try change { state in
            guard let index = state.albums.firstIndex(where: { $0.record.id == id }) else {
                throw InformationError.unavailable
            }
            let album = state.albums[index]
            let manual = Set(album.manual).subtracting(album.excluded)
            for member in members {
                guard manual.contains(member.folioID), member.hasResource,
                      let current = state.current(member.folioID), current.id == member.resource.id,
                      current.address == member.resource.address else { throw InformationError.stale }
            }
            let keys = members.map(\.folioID)
            if pinned {
                state.albums[index].pinned.formUnion(keys)
            } else {
                state.albums[index].pinned.subtract(keys)
            }
            return state.albums[index].pinned
        }
    }
}
