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
            if request.policy == .manual || NetworkVolumes.known(url) != nil || NetworkVolumes.reserved(url) { return nil }
            if request.policy == .default,
               (try? url.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) != true { return nil }
        }
        var sizes = FolioDirectorySize()
        var folders = [url]
        var links: Set<UInt64> = []
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            guard try LocalFiles.metadata(folder).st_mode & S_IFMT == S_IFDIR else { throw DirectoryFailure(.stale) }
            for file in try LocalFiles.children(of: folder) {
                try Task.checkCancellation()
                if !request.refresh && (NetworkVolumes.known(file) != nil || NetworkVolumes.reserved(file)) { continue }
                let info = try LocalFiles.metadata(file)
                if info.st_mode & S_IFMT == S_IFDIR {
                    sizes.directoryCount += 1
                    folders.append(file)
                } else {
                    sizes.fileCount += 1
                    sizes.logicalBytes += UInt64(max(0, info.st_size))
                    if info.st_nlink == 1 || links.insert(info.st_ino).inserted {
                        sizes.allocatedBytes += UInt64(max(0, info.st_blocks)) * 512
                    }
                }
            }
        }
        return sizes
    }
}
