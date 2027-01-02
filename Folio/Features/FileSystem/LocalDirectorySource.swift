import Foundation

struct DirectoryQuery {
    let location: BrowserLocation?
    let ascending: Bool
    let text: String
    let locate: Bool
    var excludeHidden = false
    var options = BrowserFilterOptions()
    var startRow = 0
    var selectionRows: [Int] = []
    var visibility = VisibilitySettings()

    func request(at location: FolioLocation, offset: Int64, limit: Int32) -> DirectoryPageQuery {
        var request = DirectoryPageQuery()
        request.location = location
        request.excludeHidden = excludeHidden
        if let resolved = visibility.resolved(at: location) { request.visibility = resolved }
        request.order = ascending ? .ascending : .descending
        request.query.text = text
        request.query.mode = locate ? .locate : .filter
        request.query.syntax = options.syntax
        request.query.caseSensitive = options.caseSensitive
        request.query.multipleTerms = options.multipleTerms
        request.query.skipFolders = !options.filterFolders
        request.window.offset = offset
        request.window.limit = limit
        return request
    }
}

@MainActor
protocol DirectoryClient {
    func list(_ query: DirectoryQuery) async throws -> BrowserDirectory
}

struct DirectoryFailure: LocalizedError {
    let message: String
    private(set) var code: FolioBrowseError?
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }

    init(_ code: FolioBrowseError) {
        self.code = code
        switch code {
        case .accessDenied: message = LocalAccessMessage.localFiles
        case .stale: message = "此位置已不存在或已更改。"
        case .unsupported: message = "此位置不支持目录浏览。"
        case .io: message = "读取目录时发生 I/O 错误。"
        case .invalidRequest: message = "目录查询条件无效。"
        case .invalidVisibility: message = "隐藏规则无效或过于复杂，请在设置的「规则」中修改。"
        case .invalidPattern: message = "表达式无效或过于复杂，请修改过滤条件。"
        case .staleResult: message = "目录内容已更改，请重新加载。"
        default: message = "无法读取此目录。"
        }
    }
}

@MainActor
final class LocalDirectorySource: DirectoryClient {
    let context: FolioContext
    var actions: FileOperations { context.operations }
    var collections: LocalCollections { LocalCollections(context: context) }

    init(context: FolioContext) {
        self.context = context
    }

    func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
        try await list(query, observingChanges: false, reusing: nil)
    }

    func list(_ query: DirectoryQuery, observingChanges: Bool,
              reusing observed: DirectoryPageQuery?) async throws -> BrowserDirectory {
        try Task.checkCancellation()
        let target = query.location == nil ? context.initialLocation : query.location?.fileLocation
        if query.location?.isRecentFiles == true {
            guard target?.source == context.source else { throw DirectoryFailure(.stale) }
            return try await context.recentFiles.directory(query)
        }
        if let target, target.address.virtual.kind == .collection {
            return try await collections.directory(at: target, query: query)
        }
        guard let location = target, location.address.local.kind == .directory else {
            throw DirectoryFailure("目录位置无效。")
        }
        return try await firstWindow(query, at: location, observingChanges: observingChanges, reusing: observed)
    }

    nonisolated static func item(_ entry: FolioDirectoryEntry) -> BrowserItem {
        let resource = entry.resource
        let key = resource.id
        let member = !resource.address.archiveMember.archiveID.isEmpty
        let id = member ? key.objectID : [key.source.instanceID, key.source.sourceID, key.objectID]
            .map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
        let bytes = resource.displayName.utf8
        let ranges = entry.highlights.map { span in
            let lower = bytes.index(bytes.startIndex, offsetBy: Int(span.start))
            let upper = bytes.index(bytes.startIndex, offsetBy: Int(span.end))
            return lower..<upper
        }
        return BrowserItem(
            id: id, name: resource.displayName,
            kind: member && resource.capabilities.list ? .directory : resource.browserKind,
            byteCount: resource.hasSizeBytes ? Int64(exactly: resource.sizeBytes) : nil,
            modifiedAt: resource.hasModifiedUnixMillis
                ? Date(timeIntervalSince1970: Double(resource.modifiedUnixMillis) / 1000) : nil,
            resource: resource, highlights: ranges, matched: entry.matched
        )
    }

    @concurrent
    static func directory(_ page: FolioDirectoryPage, retaining existing: [BrowserItem] = []) async throws -> BrowserDirectory {
        assert(!Thread.isMainThread)
        try Task.checkCancellation()
        try page.validate()
        var location = FolioLocation()
        location.source = page.directory.id.source
        location.address = page.directory.address
        var retained = [FolioResourceID: BrowserItem]()
        for item in existing {
            if let resource = item.resource { retained[resource.id] = item }
        }
        var seen = Set<FolioResourceID>()
        let items = try page.entries.map { entry in
            let id = entry.resource.id
            guard id.source == location.source, seen.insert(id).inserted else {
                throw DirectoryFailure(.staleResult)
            }
            // The watcher retains the query. An identical resource therefore
            // has identical highlights. Keep its local preview and attribute data.
            if var previous = retained[id], previous.resource == entry.resource, previous.matched == entry.matched {
                previous.resource?.accessedUnixMillis = entry.resource.accessedUnixMillis
                return previous
            }
            return Self.item(entry)
        }
        try Task.checkCancellation()
        var directory = BrowserDirectory(
            location: BrowserLocation(location), name: page.directory.displayName,
            items: items, cursor: page.hasEventCursor ? page.eventCursor : nil, resource: page.directory
        )
        directory.hiddenCount = Int(page.hiddenCount)
        let index = Int(page.locatedIndex - page.offset)
        if page.hasLocatedIndex, items.indices.contains(index) { directory.locatedID = items[index].id }
        if let failure = page.failures.first(where: { $0.error == .accessDenied }) ?? page.failures.first {
            directory.warning = "\(page.failures.count) 项读取失败。\(DirectoryFailure(failure.error).message)"
        } else if directory.cursor == nil {
            directory.warning = "无法监听此文件夹，更改后请重新加载。"
        }
        return directory
    }
}
