import CryptoKit
import Darwin
import Foundation

struct DeleteReview: Sendable {
    let sources: [FolioActionSource]
    let snapshots: [Data: DeleteStamp]
}

struct DeleteStamp: Sendable, Equatable {
    let identity: String
    let version: String
    let isDirectory: Bool
    let links: UInt16

    init(_ info: stat, path: Data) {
        isDirectory = info.st_mode & S_IFMT == S_IFDIR
        // A directory's birth time can change with its children on FTP. Files
        // must still share an identity across hard links in the same review.
        identity = isDirectory ? LocalFiles.identity(info, path: path) :
            "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
        version = LocalFiles.version(info)
        links = info.st_nlink
    }
}

extension FileScheduler {
    func capture(_ sources: [FolioActionSource], emptyTrash: Bool) throws -> DeleteReview {
        var entries: [Data: DeleteStamp] = [:]
        func visit(_ url: URL) throws {
            try Task.checkCancellation()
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
            let address = FolioAddress.with { $0.local.path = path; $0.local.kind = .file }
            guard try DeleteStamp(LocalFiles.metadata(LocalFiles.url(address)), path: path) == stamp else { throw stale }
        }
        var removed: [String: UInt16] = [:]
        func remove(_ entry: URL) throws {
            try Task.checkCancellation()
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

    func plan(_ job: inout Job, version: Data?, review: DeleteReview?, archiveFile: URL?) throws {
        let action = job.action
        let kind = action.kind
        var root: URL?
        if action.hasDestination {
            let url = try LocalFiles.url(action.destination.address)
            try NetworkVolumes.check(url, writing: true)
            let folder = try LocalFiles.resource(at: url, source: source)
            guard folder.capabilities.list && folder.capabilities.write,
                  folder.address.local.kind == .directory, action.destination.source == source else {
                throw DirectoryFailure(.accessDenied)
            }
            job.targetRoot = folder.archiveSource
            root = url
        }
        if kind == .permanentDelete {
            guard let review, review.sources == action.sources,
                  try capture(action.sources, emptyTrash: false).snapshots == review.snapshots else {
                throw ActionFailure.rejected("项目已更改，请重新确认删除。")
            }
        }
        var total: UInt64 = 0
        func append(_ input: FolioActionSource?, out url: URL?, resource: FolioResource? = nil) throws {
            let index = job.record.job.items.count
            var item = FolioJobItemResult()
            item.index = UInt64(index)
            item.state = .pending
            if let input { item.source = input }
            if let resource {
                job.sources[index] = resource
                if resource.hasSizeBytes && [.copy, .move, .moveToNewDirectory].contains(kind) {
                    item.bytesTotal = resource.sizeBytes
                    total += item.bytesTotal
                }
                if case .local = resource.address.value {
                    job.versions[index] = try LocalFiles.version(at: LocalFiles.url(resource.address))
                }
            }
            if let url {
                job.targets[index] = url
                job.record.targets[item.index] = LocalFiles.path(of: url)
            }
            job.record.job.items.append(item)
        }

        if [.createDirectory, .createFile].contains(kind) {
            guard let root else { throw DirectoryFailure(.invalidRequest) }
            let names = action.relativePaths.isEmpty ? [action.name] : action.relativePaths
            for name in names {
                // Invalid leaves are retained as individual failures.
                try append(nil, out: Self.validPath(name) ? root.appending(path: name) : nil)
            }
        } else if kind == .createArchive {
            guard let root, let first = action.sources.first else { throw DirectoryFailure(.invalidRequest) }
            for input in action.sources { _ = try LocalFiles.resolve(input) }
            let groups = action.archiveOptions.perDirectory ? action.sources : [first]
            let suffix = "." + action.archiveOptions.format.rawValue
            for item in groups {
                let defaultName = groups.count == 1 && action.sources.count > 1 ? "Archive" + suffix :
                    try LocalFiles.url(item.address).lastPathComponent + suffix
                var name = action.hasName ? action.name : defaultName
                if action.archiveOptions.volumeBytes > 0 { name += ".parts" }
                try append(item, out: root.appending(path: name))
            }
        } else if [.addToArchive, .renameArchiveMember, .removeFromArchive].contains(kind) {
            guard let first = action.sources.first, let archiveFile else { throw DirectoryFailure(.invalidRequest) }
            try append(first, out: archiveFile)
        } else {
            if kind == .moveToNewDirectory {
                guard let folder = root?.appending(path: action.name) else { throw DirectoryFailure(.invalidRequest) }
                try append(nil, out: folder)
                root = folder
            }
            for item in action.sources {
                try Task.checkCancellation()
                guard item.id.source == source else { throw DirectoryFailure(.stale) }
                if case .archiveMember(let member) = item.address.value {
                    guard kind == .copy, let root else { throw DirectoryFailure(.unsupported) }
                    let name = action.hasName ? action.name : (String(decoding: member.member, as: UTF8.self) as NSString).lastPathComponent
                    guard Self.validLeaf(name) else { throw DirectoryFailure(.invalidRequest) }
                    try append(item, out: root.appending(path: name))
                    continue
                }
                let url = try LocalFiles.resolve(item)
                let file = try LocalFiles.resource(at: url, source: source)
                if [.rename, .move, .moveToNewDirectory, .permanentDelete, .trash, .restore].contains(kind) &&
                   !file.capabilities.delete { throw DirectoryFailure(.accessDenied) }
                if let root, file.address.local.kind == .directory, kind != .createSymlink {
                    let from = url.resolvingSymlinksInPath().path
                    let destination = root.resolvingSymlinksInPath().path
                    guard destination != from, !destination.hasPrefix(from + "/") else {
                        throw ActionFailure.rejected("不能将文件夹复制或移动到自身。")
                    }
                }
                let target: URL?
                switch kind {
                case .rename: target = url.deletingLastPathComponent().appending(path: action.name)
                case .trash, .permanentDelete: target = nil
                case .restore:
                    guard trashFolders().contains(where: { $0.1.standardizedFileURL.path == url.deletingLastPathComponent().standardizedFileURL.path })
                    else { throw DirectoryFailure(.accessDenied) }
                    if let root {
                        target = root.appending(path: original(item)?.lastPathComponent ?? url.lastPathComponent)
                    } else {
                        guard let path = original(item) else { throw ActionFailure.rejected("无法确认此项目的原位置。") }
                        target = path
                    }
                case .saveEdit:
                    guard file.capabilities.write && file.capabilities.delete && file.address.local.kind == .file,
                          let version, try FileTransfer.digest(url) == version else {
                        throw ActionFailure.rejected("文件已更改或无法写入，草稿已保留。")
                    }
                    target = url
                default: target = root?.appending(path: action.hasName && kind == .copy ? action.name : url.lastPathComponent)
                }
                try append(item, out: target, resource: file)
            }
        }
        guard !job.record.job.items.isEmpty else { throw DirectoryFailure(.invalidRequest) }
        if total > 0 { job.record.job.summary.bytesTotal = total }
    }

    static func validLeaf(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    static func validPath(_ name: String) -> Bool {
        name.components(separatedBy: "/").allSatisfy(validLeaf)
    }

    func verify(_ job: Job, at index: Int) throws {
        if let target = job.targets[index] {
            try NetworkVolumes.check(target, writing: true)
        }
        if let original = job.targetRoot { _ = try LocalFiles.resolve(original) }
        let item = job.record.job.items[index]
        if item.hasSource && item.source.address.archiveMember.member.isEmpty {
            let url = try LocalFiles.resolve(item.source)
            let mutating = [.move, .rename, .moveToNewDirectory, .saveEdit, .trash, .permanentDelete].contains(job.kind)
            if let network = try NetworkVolumes.check(url, writing: mutating), network.volume.path == url.path && mutating {
                throw MountFailure.busy
            }
            if let original = job.versions[index], try LocalFiles.version(at: url) != original {
                throw ActionFailure.rejected("源项目已更改，请重新选择。")
            }
        }
        if job.kind == .moveToNewDirectory && index > 0 {
            let first = job.record.job.items[0]
            guard first.state == .completed else { throw ActionFailure.rejected("无法创建目标文件夹。") }
            _ = try LocalFiles.resolve(first.output.archiveSource)
        }
    }
}
