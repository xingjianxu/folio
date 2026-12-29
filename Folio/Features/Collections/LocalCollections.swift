import Foundation

@MainActor
struct LocalCollections {
    let context: FolioContext
    private var source: FolioSourceKey { context.source }

    func list(workspaceID: UUID) async throws -> [FolioCollectionRecord] {
        try await context.information.collections(in: workspaceID)
    }

    func get(_ id: String) async throws -> CollectionContents {
        try await context.information.collection(id)
    }

    @discardableResult
    func edit(_ change: CollectionEdit, collectionID: String = "") async throws -> String {
        do { return try await context.information.edit(change, id: collectionID) }
        catch let error as CancellationError { throw error }
        catch { throw DirectoryFailure(error.localizedDescription) }
    }

    func create(name: String, parentID: String? = nil, workspaceID: UUID? = nil) async throws -> String {
        var input = CollectionEdit.Create()
        input.name = name
        if let parentID { input.parentID = parentID }
        if let workspaceID { input.workspaceID = workspaceID.uuidString }
        return try await edit(.create(input))
    }

    func setRule(_ json: String?, for collectionID: String) async throws {
        var rule = CollectionEdit.Rule()
        if let json { rule.predicateJson = json }
        try await edit(.rule(rule), collectionID: collectionID)
    }

    func add(_ files: [SavedResource], to collectionID: String) async throws {
        var references = CollectionEdit.References()
        references.files = files.map(\.reference)
        try await edit(.add(references), collectionID: collectionID)
    }

    func changeMember(_ id: String, in collectionID: String,
                      to action: CollectionEdit.MemberChange.Action) async throws {
        var change = CollectionEdit.MemberChange()
        change.folioID = id
        change.action = action
        try await edit(.member(change), collectionID: collectionID)
    }

    func directory(at location: FolioLocation, query: DirectoryQuery) async throws -> BrowserDirectory {
        guard location.source == source, location.address.virtual.kind == .collection else {
            throw DirectoryFailure(.stale)
        }
        let collection = try await get(location.address.virtual.key)
        var items: [BrowserItem] = []
        var hiddenCount = 0
        var locatedID: BrowserItem.ID?
        var seen: Set<BrowserItem.ID> = []
        var metadata: [BrowserItem.ID: CollectionItemInfo] = [:]
        for (position, entry) in collection.members.enumerated() where entry.hasResource {
            let resource = entry.resource
            try resource.validate()
            guard resource.id.source == location.source, case .local = resource.address.value else {
                throw DirectoryFailure(.staleResult)
            }
            var directoryEntry = FolioDirectoryEntry()
            directoryEntry.resource = resource
            var item = LocalDirectorySource.item(directoryEntry)
            guard seen.insert(item.id).inserted else { continue }
            if query.excludeHidden && item.isHidden {
                hiddenCount += 1
                continue
            }
            let match = item.name.range(of: query.text, options: [.caseInsensitive, .diacriticInsensitive])
            if !query.text.isEmpty && !query.locate && match == nil { continue }
            if !query.text.isEmpty, let match {
                item.highlights = [match]
                item.matched = true
                if locatedID == nil { locatedID = item.id }
            }
            metadata[item.id] = CollectionItemInfo(reference: entry, order: Int64(position))
            items.append(item)
        }
        var snapshot = BrowserDirectory(location: BrowserLocation(location), name: collection.collection.name, items: items)
        snapshot.hiddenCount = hiddenCount
        snapshot.locatedID = locatedID
        snapshot.collection = collection
        snapshot.collectionItems = metadata
        return snapshot
    }

}

struct CollectionItemInfo {
    let reference: FolioCollectionEntry
    let order: Int64
}

extension BrowserLocation {
    var collectionID: String? {
        guard let address = fileLocation?.address.virtual,
              address.kind == .collection, !address.key.isEmpty else { return nil }
        return address.key
    }

    static func collection(_ id: String, source: FolioSourceKey) -> Self {
        var virtual = FolioVirtualAddress()
        virtual.kind = .collection
        virtual.key = id
        var location = FolioLocation()
        location.source = source
        location.address.virtual = virtual
        return Self(location)
    }
}

extension BrowserState {
    var collectionID: String? { currentLocation?.collectionID }

    /// A sidebar unpin can come from another pane or window. Refresh the
    /// action for the selected member without reloading or reordering rows.
    @MainActor
    func observeCollectionPins() async {
        guard let id = collectionID, let library = localFiles?.context.information else { return }
        for await _ in await library.changes(after: .max) {
            let pins = await library.pinnedMembers(in: id)
            guard !Task.isCancelled, collectionID == id else { return }
            observedCollectionPins = (id, pins)
        }
    }

    @MainActor @discardableResult
    func openCollection(id: String) -> Bool {
        guard let source = localFiles?.context.source,
              !id.isEmpty else { return false }
        return navigate(to: .collection(id, source: source))
    }
}
