import Foundation

@MainActor
struct ShelfCollectionSave {
    struct Saved {
        let id: String
        let name: String
        let source: FolioSourceKey
    }

    let shelf: SavedShelf
    let source: FolioSourceKey

    static func unavailableReason(_ shelf: SavedShelf, source: FolioSourceKey?) -> String? {
        if shelf.entries.isEmpty { return "暂存区为空。" }
        let instances = Set(shelf.entries.map { Data($0.source.location.source.instanceID.utf8) })
        if instances.count != 1 {
            return "暂存区包含不同资料库的引用，请只保留一个资料库的引用。"
        }
        guard let source else { return "资料库不可用。" }
        guard instances.contains(Data(source.instanceID.utf8)) else {
            return "请选择这些引用所属的资料库。"
        }
        guard source.sourceID == "local",
              shelf.entries.allSatisfy({ $0.source.location.source == source }) else {
            return "仅支持保存当前资料库的本机文件引用。"
        }
        if shelf.entries.count > 512 { return "一次最多保存 512 个引用。" }
        return nil
    }

    func save(named name: String, using localFiles: LocalDirectorySource,
              current: () -> SavedShelf) async throws -> Saved {
        func check() throws {
            let liveSource = localFiles.context.source
            if let reason = Self.unavailableReason(shelf, source: liveSource) {
                throw DirectoryFailure(reason)
            }
            let current = current()
            guard liveSource == source, current.id == shelf.id,
                  current.entries.elementsEqual(shelf.entries, by: { $0.id == $1.id && $0.source == $1.source }) else {
                throw DirectoryFailure("暂存内容或资料库已更改，请重新开始保存。")
            }
            try Task.checkCancellation()
        }
        try check()
        let files = TransferSources(sources: shelf.entries.map { .reference($0.source, shelfItemName: $0.name) })
        let resolved = try await files.resolve(in: source, page: localFiles.page)
        for (entry, item) in zip(shelf.entries, resolved.items) {
            guard let resource = item.resource, resource.capabilities.read,
                  resource.address.local.kind != .directory || resource.capabilities.list else {
                throw DirectoryFailure("无法读取暂存项目「\(entry.name)」。")
            }
        }
        // Verify the displayed snapshot again before submitting the single
        // transaction. The collection store checks each reference again.
        try check()
        let id = try await localFiles.collections.create(
            name: name, workspaceID: shelf.spaceID, from: shelf.entries.map(\.source)
        )
        return Saved(id: id, name: name, source: source)
    }
}
