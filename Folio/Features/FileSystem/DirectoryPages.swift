
extension DirectoryEventClient {
    /// Start without a version. A page can contain fewer rows than the requested
    /// block size, or clamp the offset to the end after deletions.
    func firstWindow(_ query: DirectoryQuery, at location: FolioLocation, observingChanges: Bool = false,
                     reusing observed: DirectoryPageQuery? = nil) async throws -> BrowserDirectory {
        let offset = DirectoryWindow.start(query.startRow)
        let request = query.request(at: location, offset: Int64(offset), limit: Int32(DirectoryWindow.size))
        let page: FolioDirectoryPage
        if let observed {
            var key = request
            key.window = observed.window
            if key == observed {
                var exact = request
                exact.window.expectedVersion = observed.window.expectedVersion
                page = try await self.page(for: exact)
            } else {
                page = try await refreshPage(for: request)
            }
        } else if observingChanges {
            page = try await refreshPage(for: request)
        } else {
            page = try await self.page(for: request)
        }
        guard page.offset == min(request.window.offset, page.total),
              page.directory.id.source == location.source,
              page.directory.address.local.kind == .directory else { throw DirectoryFailure(.staleResult) }

        let total = Int(page.total)
        let row = page.hasLocatedIndex ? Int(page.locatedIndex) : min(query.startRow, max(0, total - 1))
        let target = total <= DirectoryWindow.size ? 0 : DirectoryWindow.start(row)
        var directory = try await LocalDirectorySource.directory(page)
        if page.offset == 0, page.entries.count == total { return directory }
        guard page.hasVersion else { throw DirectoryFailure(.staleResult) }
        var window = DirectoryWindow(version: page.version, total: total, query: query, initialRow: row)
        let items = try await block(at: target, window: window, directory: directory,
                                    prefix: page.offset == target ? directory.items : [])
        directory.items = items
        if page.hasLocatedIndex { directory.locatedID = items[row - target].id }
        if total > items.count {
            try window.insert(items, at: target, keeping: [target])
            // A selected row can be outside the viewport or across a block
            // boundary after a change. Revalidate a bounded set of hints.
            for row in query.selectionRows where (0..<total).contains(row) {
                let start = DirectoryWindow.start(row)
                if window.blocks.count == DirectoryWindow.capacity { break }
                guard window.blocks[start] == nil else { continue }
                let extra = try await block(at: start, window: window, directory: directory)
                try window.insert(extra, at: start, keeping: Array(window.blocks.keys))
            }
            directory.items = window.items
            directory.window = window
        }
        return directory
    }

    func block(at start: Int, window: DirectoryWindow, directory: BrowserDirectory,
               prefix: [BrowserItem] = []) async throws -> [BrowserItem] {
        try await DirectoryBlockSource(window, directory).block(at: start, using: self, prefix: prefix)
    }
}

/// A reusable read needs the query and its validation context, never the
/// resident blocks. In particular, a slow read must not pin an evicted window.
struct DirectoryBlockSource {
    private let query: DirectoryQuery
    private let target: FolioLocation
    private let directoryID: FolioResourceID?
    private let version: UInt64
    private let total: Int
    private let hiddenCount: Int
    private let cursor: FolioEventCursor?

    init(_ listing: DirectoryListing) throws {
        guard let directory = listing.snapshot, let window = directory.window else {
            throw DirectoryFailure(.staleResult)
        }
        try self.init(window, directory)
    }

    init(_ window: DirectoryWindow, _ directory: BrowserDirectory) throws {
        guard let target = directory.location.fileLocation else { throw DirectoryFailure(.invalidRequest) }
        self.target = target
        query = window.query
        directoryID = directory.resource?.id
        version = window.version
        total = window.total
        hiddenCount = directory.hiddenCount
        cursor = directory.cursor
    }

    @MainActor
    func block(at start: Int, using client: any DirectoryEventClient,
               prefix: [BrowserItem] = []) async throws -> [BrowserItem] {
        let count = min(DirectoryWindow.size, total - start)
        var items = prefix
        while items.count < count {
            try Task.checkCancellation()
            var request = query.request(at: target, offset: Int64(start + items.count),
                                         limit: Int32(count - items.count))
            request.window.expectedVersion = version
            let page = try await client.page(for: request)
            try Task.checkCancellation()
            guard page.offset == request.window.offset, page.total == total, page.hasVersion,
                  page.hiddenCount == hiddenCount,
                  page.version == version, page.directory.id == directoryID,
                  (page.hasEventCursor ? page.eventCursor : nil) == cursor,
                  !page.entries.isEmpty, page.entries.count <= request.window.limit else {
                throw DirectoryFailure(.staleResult)
            }
            items += try await LocalDirectorySource.directory(page).items
        }
        guard items.count == count, Set(items.map(\.id)).count == count else {
            throw DirectoryFailure(.staleResult)
        }
        return items
    }
}
