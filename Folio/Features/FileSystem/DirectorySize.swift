import Foundation

@MainActor
protocol DirectorySizeClient: DirectoryClient {
    func measureDirectory(_ request: DirectorySizeQuery) async throws -> FolioDirectorySize?
}

extension LocalDirectorySource: DirectorySizeClient {
    func measureDirectory(_ request: DirectorySizeQuery) async throws -> FolioDirectorySize? {
        #if DEBUG
        try await context.waitForDirectoryReads()
        #endif
        try request.validate()
        guard request.location.source == context.source else { throw DirectoryFailure(.accessDenied) }
        return try await Self.measure(request)
    }

    @concurrent
    private static func measure(_ request: DirectorySizeQuery) async throws -> FolioDirectorySize? {
        let url = try LocalFiles.url(request.location.address)
        if !request.refresh {
            if request.policy == .manual || NetworkVolumes.known(url) != nil { return nil }
            if request.policy == .default,
               (try? url.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) != true { return nil }
        }
        try Task.checkCancellation()
        guard try LocalFiles.metadata(url).st_mode & S_IFMT == S_IFDIR else { throw DirectoryFailure(.stale) }
        var sizes = FolioDirectorySize()
        var folders = [try LocalFiles.children(of: url).makeIterator()]
        var links: Set<UInt64> = []
        while !folders.isEmpty {
            try Task.checkCancellation()
            guard let file = folders[folders.count - 1].next() else {
                folders.removeLast()
                continue
            }
            if !request.refresh && NetworkVolumes.known(file) != nil { continue }
            let info = try LocalFiles.metadata(file)
            if info.st_mode & S_IFMT == S_IFDIR {
                sizes.directoryCount += 1
                // Descend as soon as lstat confirms the entry is a directory.
                folders.append(try LocalFiles.children(of: file).makeIterator())
            } else {
                sizes.fileCount += 1
                sizes.logicalBytes += UInt64(max(0, info.st_size))
                if info.st_nlink == 1 || links.insert(info.st_ino).inserted {
                    sizes.allocatedBytes += UInt64(max(0, info.st_blocks)) * 512
                }
            }
        }
        return sizes
    }
}
