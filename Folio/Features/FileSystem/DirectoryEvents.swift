import Foundation

enum DirectoryChange: Sendable {
    case contents
    case reload
}

@MainActor
protocol DirectoryEventClient: DirectoryClient {
    func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage
    func refreshPage(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage
    func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                 receive: (DirectoryChange) async throws -> Bool) async throws
}

extension DirectoryEventClient {
    func refreshPage(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
        try await page(for: request)
    }
}

extension LocalDirectorySource: DirectoryEventClient {
    func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
        try await context.page(request)
    }

    func refreshPage(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
        try await context.page(request, observingChanges: true)
    }

    func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                 receive: (DirectoryChange) async throws -> Bool) async throws {
        guard location.source == context.source else { throw DirectoryFailure(.stale) }
        let directory = try LocalFiles.url(location.address)
        let changes = try DirectoryChanges(url: directory, after: cursor.sequence)
        defer { changes.close() }
        for await change in changes.stream {
            try Task.checkCancellation()
            if try await !receive(change) { break }
        }
    }
}

extension BrowserDirectory {
    /// A coalesced FSEvents delivery may describe several renames, replacements
    /// and deletions. Reconcile against one consistent ordering and publish it
    /// atomically so a move never temporarily drops the selected identity.
    @MainActor
    func mergingChanges(_ page: FolioDirectoryPage, at target: FolioLocation) async throws -> BrowserDirectory? {
        try Task.checkCancellation()
        guard window == nil, let cursor, let resource,
              page.offset == 0, page.directory.id == resource.id, page.directory.address == target.address,
              page.failures.isEmpty, page.entries.count == page.total, page.hasEventCursor,
              page.eventCursor.sequence >= cursor.sequence else { return nil }
        return try await LocalDirectorySource.directory(page, retaining: items)
    }
}
