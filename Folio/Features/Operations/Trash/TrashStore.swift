import Darwin
import Foundation

/// Handles trash folder enumeration, moving items to trash, listing trash entries,
/// and reviewed recursive deletion off the `FileScheduler` actor.
struct TrashStore: Sendable {
    let directory: URL
    let source: FolioSourceKey

    var isolatedTrash: Bool {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        return env["FOLIO_TEST_TRASH_DATA_DIR"] == directory.path || env["FOLIO_TEST_DATA_DIR"] == directory.path ||
            env["XCTestConfigurationFilePath"] != nil || env["XCTestSessionIdentifier"] != nil
        #else
        return false
        #endif
    }

    func trashFolders() -> [(String, URL)] {
        if isolatedTrash { return ["Studio", "Archive"].map { ($0, directory.appending(path: $0)) } }
        let files = FileManager.default
        let roots = files.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        var bins = [("/", URL.homeDirectory.appending(path: ".Trash"))]
        var paths: Set<String> = [bins[0].1.path]
        for url in roots {
            guard let bin = try? files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false),
                  paths.insert(bin.path).inserted else { continue }
            bins.append((url.lastPathComponent, bin))
        }
        return bins
    }

    func moveToTrash(_ url: URL) throws -> URL {
        let files = FileManager.default
        if isolatedTrash {
            let bin = directory.appending(path: "Studio")
            try files.createDirectory(at: bin, withIntermediateDirectories: true)
            let urlInTrash = bin.appending(path: url.lastPathComponent)
            let target = files.fileExists(atPath: urlInTrash.path) ? FileScheduler.freeName(urlInTrash) : urlInTrash
            try FileTransfer.publish(url, to: target)
            return target
        }
        var result: NSURL?
        try files.trashItem(at: url, resultingItemURL: &result)
        guard let result else { throw ActionFailure.rejected("已移入废纸篓，无法确定还原位置。") }
        return result as URL
    }

    func list(knownOrigins: [FolioActionSource: (FolioAddress, Int64)]) throws -> TrashListing {
        var listing = TrashListing(source: source)
        for (label, folder) in trashFolders() {
            var volume = FolioTrashVolume()
            volume.deviceID = LocalFiles.path(of: folder)
            volume.displayName = label
            do {
                let contents = try LocalFiles.children(of: folder)
                for child in contents where child.lastPathComponent != ".DS_Store" {
                    try BlockingIO.checkCancellation()
                    var entry = FolioTrashEntry()
                    entry.resource = try LocalFiles.resource(at: child, source: source)
                    if let (origin, time) = knownOrigins[entry.resource.archiveSource] {
                        entry.original.source = source
                        entry.original.address = origin
                        entry.deletedUnixMillis = time
                    }
                    volume.entries.append(entry)
                }
            } catch CocoaError.fileReadNoSuchFile {
                volume.error = .unsupported
            } catch CocoaError.fileReadNoPermission {
                volume.error = .accessDenied
            } catch {
                volume.error = .io
            }
            try listing.append(volume)
        }
        if isolatedTrash {
            try listing.append(.with {
                $0.deviceID = Data("ReadOnly".utf8)
                $0.displayName = "ReadOnly"
                $0.error = .unsupported
            })
        }
        return listing
    }

    func captureDeleteReview(_ sources: [FolioActionSource], emptyTrash: Bool) throws -> DeleteReview {
        var entries: [Data: DeleteStamp] = [:]
        func visit(_ url: URL) throws {
            try BlockingIO.checkCancellation()
            let path = LocalFiles.path(of: url)
            if let network = try NetworkVolumes.check(url, writing: true), network.volume.path == url.path {
                throw ActionFailure.rejected("请使用卸载操作断开网络卷。")
            }
            let stamp = try DeleteStamp(LocalFiles.metadata(url), path: path)
            guard path.count > 1, entries[path] == nil else { throw DirectoryFailure(.stale) }
            entries[path] = stamp
            if stamp.isDirectory {
                for child in try LocalFiles.children(of: url) {
                    try visit(child)
                }
            }
        }
        let bins = emptyTrash ? trashFolders().map { $0.1.standardizedFileURL.path } : []
        for item in sources {
            let url = try LocalFiles.resolve(item)
            guard !emptyTrash || bins.contains(url.deletingLastPathComponent().standardizedFileURL.path)
            else { throw ActionFailure.rejected("废纸篓内容已变化。") }
            try visit(url)
        }
        return DeleteReview(sources: sources, snapshots: entries)
    }

    func removeReviewed(_ url: URL, review: DeleteReview?) throws {
        guard let review else { throw ActionFailure.invalidResponse }
        let root = LocalFiles.path(of: url)
        let relevant = review.snapshots.filter { $0.key == root || $0.key.starts(with: root + [47]) }
        let stale = ActionFailure.rejected("项目已更改，请重新确认删除。")
        // Check the entire tree before deleting even the first child. A
        // directory is only removed when empty, never recursively by path.
        for (path, stamp) in relevant {
            try BlockingIO.checkCancellation()
            let address = FolioAddress.with { $0.local.path = path; $0.local.kind = .file }
            guard try DeleteStamp(LocalFiles.metadata(LocalFiles.url(address)), path: path) == stamp else { throw stale }
        }
        var removed: [String: UInt16] = [:]
        func remove(_ entry: URL) throws {
            try BlockingIO.checkCancellation()
            let path = LocalFiles.path(of: entry)
            guard let expected = relevant[path] else { throw stale }
            let observed = try DeleteStamp(LocalFiles.metadata(entry), path: path)
            guard expected.identity == observed.identity else { throw stale }
            if expected.isDirectory {
                guard observed == expected else { throw stale }
                for child in try LocalFiles.children(of: entry) {
                    try remove(child)
                }
                guard try DeleteStamp(LocalFiles.metadata(entry), path: path).identity == expected.identity,
                      rmdir(entry.path) == 0 else { throw stale }
            } else {
                let prior = removed[expected.identity, default: 0]
                guard expected == observed || (prior > 0 && expected.links == observed.links + prior &&
                    expected.version.split(separator: ":").suffix(2) == observed.version.split(separator: ":").suffix(2))
                else { throw stale }
                guard unlink(entry.path) == 0 else { throw LocalFiles.error() }
                removed[expected.identity] = prior + 1
            }
        }
        try remove(url)
    }
}
