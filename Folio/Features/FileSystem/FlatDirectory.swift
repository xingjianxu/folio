import Foundation

@MainActor
protocol FlatDirectoryClient: DirectoryClient {
    func listFlat(_ request: FlatDirectoryQuery,
                  receive: (FolioFlatBatch) async throws -> Bool) async throws
}

extension LocalDirectorySource: FlatDirectoryClient {
    func listFlat(_ request: FlatDirectoryQuery,
                  receive: (FolioFlatBatch) async throws -> Bool) async throws {
        try request.validate()
        guard request.location.source == context.source else { throw DirectoryFailure(.accessDenied) }
        let scan = try DirectoryWalk(request)
        while let batch = try await scan.next() {
            try Task.checkCancellation()
            if try await !receive(batch) { break }
        }
    }
}

private actor DirectoryWalk {
    private let options: FlatDirectoryQuery
    private let relativePathOffset: Int
    private var folders: [(URL, UInt32)]
    private var entries: [URL] = []
    private var depth: UInt32 = 1
    private var canDelete = false

    init(_ request: FlatDirectoryQuery) throws {
        let root = try LocalFiles.url(request.location.address)
        let rootPath = LocalFiles.path(of: root)
        relativePathOffset = rootPath.count == 1 ? 1 : rootPath.count + 1
        folders = [(root, 1)]
        options = request
    }

    func next() throws -> FolioFlatBatch? {
        var batch = FolioFlatBatch()
        while batch.entries.count + batch.failures.count < 128 {
            try Task.checkCancellation()
            do {
                if entries.isEmpty {
                    guard let next = folders.popLast() else { break }
                    depth = next.1
                    guard !options.hasMaxDepth || depth <= options.maxDepth else { continue }
                    canDelete = LocalFiles.canDeleteChildren(of: next.0)
                    entries = try LocalFiles.children(of: next.0)
                        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
                }
                guard let url = entries.popLast() else { continue }
                let item = try LocalFiles.resource(at: url, source: options.location.source, canDelete: canDelete)
                if options.excludeHidden && item.isHidden { continue }
                switch item.address.local.kind {
                case .directory:
                    let relative = Data(item.address.local.path.dropFirst(relativePathOffset))
                    if options.excludedDirectories.contains(relative) ||
                        options.excludedDirectories.contains(Data(url.lastPathComponent.utf8)) { continue }
                    folders.append((url, depth + 1))
                    if options.mode == .files { continue }
                    if options.mode == .emptyDirectories {
                        guard try LocalFiles.names(in: url).isEmpty else { continue }
                    }
                case .file:
                    if options.mode == .emptyDirectories { continue }
                    guard options.fileExtensions.isEmpty || options.fileExtensions.contains(where: {
                        $0.caseInsensitiveCompare(url.pathExtension) == .orderedSame
                    }) else { continue }
                default: continue
                }
                batch.entries.append(item)
            } catch {
                batch.failures.append(.with { $0.error = .io })
            }
        }
        guard !batch.entries.isEmpty || !batch.failures.isEmpty else { return nil }
        try batch.validate(for: options)
        return batch
    }
}
