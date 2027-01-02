import Foundation

/// External file URLs have no Folio identity. A Folio reference must also
/// match the same object, even when the original path still exists.
enum TransferSource {
    case reference(SavedResource, shelfItemName: String? = nil)
    case localFile(Data)

    var path: Data {
        switch self {
        case .reference(let reference, _): reference.location.address.local.path
        case .localFile(let path): path
        }
    }

    func invalid(_ reason: String) -> ActionFailure {
        if case .reference(_, let name?) = self {
            return .rejected("暂存项目「\(name)」\(reason)，请移除引用后重新加入。")
        }
        return .rejected("来源项目\(reason)，请刷新后重新选择并复制。")
    }

    func parentPath(in source: FolioSourceKey) throws -> Data {
        if case .reference(let reference, _) = self {
            guard reference.location.source.instanceID.utf8.elementsEqual(source.instanceID.utf8) else {
                throw ActionFailure.rejected("无法在不同数据目录之间传输文件。")
            }
            guard reference.location.source == source else { throw DirectoryFailure(.unsupported) }
        }
        let parts = path.dropFirst().split(separator: 0x2F, omittingEmptySubsequences: false)
        guard source.sourceID == "local", path.first == 0x2F, !path.contains(0),
              let separator = path.lastIndex(of: 0x2F),
              !parts.contains(where: { $0.isEmpty || $0 == Data(".".utf8) || $0 == Data("..".utf8) }) else {
            throw ActionFailure.rejected("来源不是有效的本机文件。")
        }
        return separator == path.startIndex ? Data([0x2F]) : Data(path[..<separator])
    }
}

/// Resolve each parent only once, using versioned pages without the pane's
/// filter. Never mix a partial selection with a valid subset of the pasteboard.
@MainActor
struct TransferSources {
    typealias Page = (DirectoryPageQuery) async throws -> FolioDirectoryPage
    let sources: [TransferSource]
    var covered: [SavedResource] = []

    struct Resolved {
        let selections: [TransferSelection]
        let items: [BrowserItem]
        var covered: [SavedResource] = []
    }

    func action(_ kind: TransferKind, to target: FolioResource, in source: FolioSourceKey,
                verify: Bool = false,
                validate: ((Resolved, FolioResource) throws -> Void)? = nil,
                page: Page) async throws -> FileAction {
        guard target.id.source.instanceID.utf8.elementsEqual(source.instanceID.utf8),
              target.id.source == source, target.address.local.kind == .directory,
              let destination = target.transferLocation.fileLocation else {
            throw ActionFailure.rejected("请选择当前数据目录中的目标文件夹。")
        }
        let resolved = try await resolve(in: source, page: page)
        for selection in resolved.selections {
            if let reason = selection.problem(kind, destination: target) {
                throw ActionFailure.rejected(reason)
            }
        }
        let query = DirectoryQuery(location: target.transferLocation, ascending: true, text: "", locate: false)
        let current = try await page(query.request(at: destination, offset: 0, limit: 1)).directory
        guard current.id == target.id, current.address == target.address, current.capabilities.write else {
            throw ActionFailure.rejected("目标文件夹已更改或不可写，请重新选择。")
        }
        try validate?(resolved, current)
        let items = resolved.items
        return kind.action(items, to: target.transferLocation, verify: verify)
    }

    func resolve(in source: FolioSourceKey, page: Page) async throws -> Resolved {
        guard !sources.isEmpty, Set(sources.map(\.path)).count == sources.count else {
            throw ActionFailure.rejected("请选择不重复的来源项目。")
        }
        // Reject a foreign instance or malformed path before any lookup.
        let groups = try Dictionary(grouping: sources) { try $0.parentPath(in: source) }
        if !covered.isEmpty {
            let folders = Set(sources.compactMap { entry -> Data? in
                guard case .reference(let root, _) = entry,
                      root.location.address.local.kind == .directory else { return nil }
                return entry.path
            })
            guard covered.allSatisfy({ ref in
                ref.location.source == source &&
                    FileOperationBatch.hasAncestor(of: ref.location.address.local.path, in: folders)
            }) else { throw ActionFailure.rejected(FileOperationBatch.stale) }
            let extra = TransferSources(sources: covered.map { .reference($0) })
            do { _ = try await extra.resolve(in: source, page: page) }
            catch {
                try Task.checkCancellation()
                throw ActionFailure.rejected(FileOperationBatch.stale)
            }
        }
        var selections: [TransferSelection] = []
        var resolved: [Data: BrowserItem] = [:]
        for (parent, group) in groups {
            var folder = FolioLocation()
            folder.source = source
            folder.address.local.kind = .directory
            folder.address.local.path = parent
            let selection = try await resolve(group, in: folder, page: page)
            selections.append(selection)
            for (source, item) in zip(group, selection.items) { resolved[source.path] = item }
        }
        let items = sources.compactMap { resolved[$0.path] }
        guard items.count == sources.count else { throw DirectoryFailure(.stale) }
        return Resolved(selections: selections, items: items, covered: covered)
    }

    private func resolve(_ group: [TransferSource], in folder: FolioLocation,
                         page: Page) async throws -> TransferSelection {
        let query = DirectoryQuery(location: BrowserLocation(folder), ascending: true, text: "", locate: false)
        var request = query.request(at: folder, offset: 0, limit: Int32(DirectoryWindow.size))
        let paths = Set(group.map(\.path))
        var found: [Data: BrowserItem] = [:]
        while true {
            let result = try await page(request)
            guard result.directory.id.source == folder.source, result.directory.address == folder.address,
                  result.offset == request.window.offset,
                  !request.window.hasExpectedVersion ||
                    (result.hasVersion && result.version == request.window.expectedVersion) else {
                throw DirectoryFailure(.staleResult)
            }
            for entry in result.entries where paths.contains(entry.resource.address.local.path) {
                found[entry.resource.address.local.path] = LocalDirectorySource.item(entry)
            }
            if found.count == paths.count {
                let items = try group.map { item in
                    guard let match = found[item.path], let resource = match.resource else {
                        throw DirectoryFailure(.stale)
                    }
                    if case .reference(let reference, _) = item {
                        let id = reference.reference.id
                        guard reference.matches(resource),
                              id.source.instanceID.utf8.elementsEqual(resource.id.source.instanceID.utf8),
                              id.objectID.utf8.elementsEqual(resource.id.objectID.utf8) else {
                            throw item.invalid("已更改")
                        }
                    }
                    return match
                }
                return TransferSelection(origin: result.directory, items: items)
            }
            request.window.offset += Int64(result.entries.count)
            guard result.hasVersion, !result.entries.isEmpty, request.window.offset < result.total else {
                guard let missing = group.first(where: { found[$0.path] == nil }) else {
                    throw DirectoryFailure(.stale)
                }
                throw missing.invalid("已失效或无法读取")
            }
            request.window.expectedVersion = result.version
        }
    }
}
