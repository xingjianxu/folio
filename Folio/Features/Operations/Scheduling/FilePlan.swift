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
        // Track the inode across hard links in the same review.
        identity = LocalFiles.objectIdentity(info, path: path)
        version = LocalFiles.version(info)
        links = info.st_nlink
    }
}

enum FilePlanner {
    static func plan(
        _ job: inout ScheduledFileJob,
        source: FolioSourceKey,
        trashStore: TrashStore,
        knownOrigins: [FolioActionSource: URL],
        version: Data?,
        review: DeleteReview?,
        archiveFile: URL?
    ) throws {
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
                  try trashStore.captureDeleteReview(action.sources, emptyTrash: false).snapshots == review.snapshots else {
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
                try append(nil, out: FileScheduler.validPath(name) ? root.appending(path: name) : nil)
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
            let trashPaths = kind == .restore ? trashStore.trashFolders().map { $0.1.standardizedFileURL.path } : []
            for item in action.sources {
                try BlockingIO.checkCancellation()
                guard item.id.source == source else { throw DirectoryFailure(.stale) }
                if case .archiveMember(let member) = item.address.value {
                    guard kind == .copy, let root else { throw DirectoryFailure(.unsupported) }
                    let name = action.hasName ? action.name : (String(decoding: member.member, as: UTF8.self) as NSString).lastPathComponent
                    guard FileScheduler.validLeaf(name) else { throw DirectoryFailure(.invalidRequest) }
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
                    guard trashPaths.contains(url.deletingLastPathComponent().standardizedFileURL.path)
                    else { throw DirectoryFailure(.accessDenied) }
                    if let root {
                        target = root.appending(path: knownOrigins[item]?.lastPathComponent ?? url.lastPathComponent)
                    } else {
                        guard let path = knownOrigins[item] else { throw ActionFailure.rejected("无法确认此项目的原位置。") }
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

    static func verify(_ job: ScheduledFileJob, at index: Int) throws {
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

extension FileScheduler {
    func capture(_ sources: [FolioActionSource], emptyTrash: Bool) async throws -> DeleteReview {
        let store = trashStore
        return try await BlockingIO.run(queue: .transfer) {
            try store.captureDeleteReview(sources, emptyTrash: emptyTrash)
        }
    }

    func removeReviewed(_ url: URL, review: DeleteReview?) async throws {
        let store = trashStore
        try await BlockingIO.run(queue: .transfer) {
            try store.removeReviewed(url, review: review)
        }
    }

    static func validLeaf(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    static func validPath(_ name: String) -> Bool {
        name.components(separatedBy: "/").allSatisfy(validLeaf)
    }

    func verify(_ job: Job, at index: Int) async throws {
        try await BlockingIO.run(queue: .transfer) {
            try FilePlanner.verify(job, at: index)
        }
    }
}
