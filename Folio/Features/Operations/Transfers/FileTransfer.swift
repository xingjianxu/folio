import CryptoKit
import Darwin
import Foundation

enum FileTransfer {
    static let changed = ActionFailure.rejected("文件或目标位置已更改，已停止操作。")

    static func digest(_ url: URL, length: UInt64? = nil) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw LocalFiles.error() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG else { throw changed }
        var remaining = length ?? UInt64(info.st_size)
        var hash = SHA256()
        while remaining > 0 {
            try Task.checkCancellation()
            guard let data = try file.read(upToCount: Int(min(remaining, 1 << 20))), !data.isEmpty else { throw changed }
            hash.update(data: data)
            remaining -= UInt64(data.count)
        }
        return Data(hash.finalize())
    }

    static func staging(at output: URL) -> URL {
        output.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString).tmp")
    }

    /// Keep the identity of a private staging entry. After an interrupted
    /// replacement this name may belong to the displaced file instead.
    /// When bound to an open descriptor, track the live vnode across filesystems
    /// such as exFAT whose synthesized inode changes on first cluster allocation.
    struct StagingEntry {
        private let url: URL
        private var stamp: DeleteStamp
        private let device: dev_t
        private let persistentIdentity: Bool
        private var handle: FileHandle?

        init(_ url: URL, handle: FileHandle? = nil) throws {
            self.url = url
            self.handle = handle
            let path = LocalFiles.path(of: url)
            if let handle {
                var info = stat()
                guard fstat(handle.fileDescriptor, &info) == 0 else { throw LocalFiles.error() }
                let observed = try LocalFiles.metadata(url)
                guard FileTransfer.sameOpenObject(info, observed, path: path) else { throw FileTransfer.changed }
                stamp = DeleteStamp(info, path: path)
                device = info.st_dev
                persistentIdentity = LocalFiles.supportsPersistentObjectIDs(for: handle.fileDescriptor)
            } else {
                let info = try LocalFiles.metadata(url)
                stamp = DeleteStamp(info, path: path)
                device = info.st_dev
                persistentIdentity = LocalFiles.supportsPersistentObjectIDs(at: url)
            }
        }

        @discardableResult
        mutating func verifyAndRefresh() throws -> stat {
            let path = LocalFiles.path(of: url)
            let observed = try LocalFiles.metadata(url)
            guard let handle else {
                guard DeleteStamp(observed, path: path).identity == stamp.identity else { throw FileTransfer.changed }
                return observed
            }
            var live = stat()
            guard fstat(handle.fileDescriptor, &live) == 0 else { throw LocalFiles.error() }
            if persistentIdentity {
                guard DeleteStamp(live, path: path).identity == stamp.identity else { throw FileTransfer.changed }
            } else {
                guard live.st_dev == device,
                      (live.st_mode & S_IFMT == S_IFDIR) == stamp.isDirectory else { throw FileTransfer.changed }
            }
            guard FileTransfer.sameOpenObject(live, observed, path: path) else { throw FileTransfer.changed }
            stamp = DeleteStamp(live, path: path)
            return observed
        }

        /// Snapshot the live descriptor identity before closing it so cleanUp()
        /// can still recognize the staged entry if publish subsequently fails.
        mutating func detach() throws {
            _ = try verifyAndRefresh()
            handle = nil
        }

        func cleanUp() {
            let path = LocalFiles.path(of: url)
            guard let observed = try? LocalFiles.metadata(url) else { return }
            if let handle {
                var live = stat()
                guard fstat(handle.fileDescriptor, &live) == 0,
                      live.st_dev == device,
                      (!persistentIdentity || DeleteStamp(live, path: path).identity == stamp.identity),
                      FileTransfer.sameOpenObject(live, observed, path: path) else { return }
            } else {
                guard DeleteStamp(observed, path: path).identity == stamp.identity else { return }
            }
            if stamp.isDirectory { try? FileManager.default.removeItem(at: url) }
            else { unlink(url.path) }
        }
    }

    private static func sameOpenObject(_ live: stat, _ observed: stat, path: Data) -> Bool {
        DeleteStamp(live, path: path).identity == DeleteStamp(observed, path: path).identity &&
            live.st_size == observed.st_size && live.st_mode == observed.st_mode &&
            live.st_nlink == observed.st_nlink &&
            live.st_mtimespec.tv_sec == observed.st_mtimespec.tv_sec &&
            live.st_mtimespec.tv_nsec == observed.st_mtimespec.tv_nsec
    }

    private static func matches(_ file: URL, _ expected: stat, persistentIdentity: Bool = true) -> Bool {
        guard let observed = try? LocalFiles.metadata(file) else { return false }
        // A rename changes ctime, but leaves the object, mtime and size intact.
        // On filesystems without persistent object IDs (e.g. exFAT), renaming a
        // 0-byte file can also change its synthesized st_ino.
        let path = LocalFiles.path(of: file)
        let sameIdentity: Bool
        if persistentIdentity || expected.st_size > 0 || expected.st_mode & S_IFMT == S_IFDIR {
            sameIdentity = DeleteStamp(observed, path: path).identity == DeleteStamp(expected, path: path).identity
        } else {
            sameIdentity = observed.st_dev == expected.st_dev &&
                observed.st_birthtimespec.tv_sec == expected.st_birthtimespec.tv_sec &&
                observed.st_birthtimespec.tv_nsec == expected.st_birthtimespec.tv_nsec
        }
        return sameIdentity &&
            observed.st_size == expected.st_size && observed.st_mode == expected.st_mode &&
            observed.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec &&
            observed.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec
    }

    static func publish(_ work: URL, to target: URL, replacing expected: String? = nil) throws {
        guard let expected else {
            guard try publishIfVacant(work, to: target) else { throw ActionFailure.rejected("目标位置已有同名项目。") }
            return
        }
        try Task.checkCancellation()
        if let entry = try NetworkVolumes.check(target, writing: true) {
            return try NetworkFileSafety.publish(work, to: target, expected: expected, volume: entry)
        }
        let incoming = try LocalFiles.metadata(work)
        let previous = try LocalFiles.metadata(target)
        guard incoming.st_mode & S_IFMT == S_IFREG, previous.st_mode & S_IFMT == S_IFREG,
              LocalFiles.version(previous) == expected else { throw changed }
        try exchange(work, with: target, incoming: incoming, previous: previous)
    }

    /// Only an occupied name is retryable. The caller still owns the complete staged file.
    static func publishIfVacant(_ work: URL, to target: URL) throws -> Bool {
        try Task.checkCancellation()
        if let entry = try NetworkVolumes.check(target, writing: true) {
            if (try? LocalFiles.metadata(target)) != nil { return false }
            try NetworkFileSafety.publish(work, to: target, expected: nil, volume: entry)
        } else if renamex_np(work.path, target.path, UInt32(RENAME_EXCL)) != 0 {
            if errno == EEXIST { return false }
            guard [ENOTSUP, EINVAL, ENOSYS].contains(errno) else { throw LocalFiles.error() }
            return try publishWithoutExclusiveRename(work, to: target)
        }
        return true
    }

    /// Local filesystems such as exFAT and FAT do not implement RENAME_EXCL.
    /// Confirm the target name is absent (or refers to the same entry in a
    /// case-only rename on a case-insensitive volume) before renaming.
    private static func publishWithoutExclusiveRename(_ work: URL, to target: URL) throws -> Bool {
        let incoming = try LocalFiles.metadata(work)
        var existing = stat()
        if lstat(target.path, &existing) == 0 {
            guard isCaseOnlyRename(work, to: target, incoming: incoming, existing: existing) else { return false }
        } else if errno != ENOENT {
            throw LocalFiles.error()
        }
        let persistent = LocalFiles.supportsPersistentObjectIDs(at: work)
        guard rename(work.path, target.path) == 0 else { throw LocalFiles.error() }
        guard matches(target, incoming, persistentIdentity: persistent) else { throw changed }
        return true
    }

    private static func isCaseOnlyRename(_ work: URL, to target: URL, incoming: stat, existing: stat) -> Bool {
        let workPath = LocalFiles.path(of: work)
        let targetPath = LocalFiles.path(of: target)
        guard workPath != targetPath,
              incoming.st_mode & S_IFMT == S_IFDIR || incoming.st_nlink == 1,
              LocalFiles.path(of: work.deletingLastPathComponent()) == LocalFiles.path(of: target.deletingLastPathComponent()),
              work.lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame else {
            return false
        }
        return sameOpenObject(incoming, existing, path: targetPath)
    }

    static func exchange(_ work: URL, with target: URL, incoming: stat, previous: stat) throws {
        let swap = UInt32(RENAME_SWAP)
        if renamex_np(work.path, target.path, swap) != 0 {
            let failure = errno
            guard [ENOTSUP, EINVAL, ENOSYS].contains(failure),
                  incoming.st_dev != previous.st_dev || incoming.st_ino != previous.st_ino else {
                errno = failure
                throw LocalFiles.error()
            }
            let persistent = LocalFiles.supportsPersistentObjectIDs(at: target)
            guard matches(work, incoming),
                  try LocalFiles.version(at: target) == LocalFiles.version(previous) else { throw changed }
            guard rename(work.path, target.path) == 0 else { throw LocalFiles.error() }
            guard matches(target, incoming, persistentIdentity: persistent) else { throw changed }
            return
        }
        // A concurrent rename can win between the preflight and swap.
        // Preserve unexpected entries and reverse the swap if possible.
        guard matches(target, incoming), matches(work, previous) else {
            if matches(target, incoming) { _ = renamex_np(work.path, target.path, swap) }
            throw changed
        }
        guard unlink(work.path) == 0 else { throw LocalFiles.error() }
    }

    @discardableResult
    static func write(_ data: Data, to target: URL, replacing expected: String? = nil) throws -> Bool {
        let remote = try NetworkVolumes.check(target, writing: true)
        let temporary = staging(at: target)
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LocalFiles.error() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var staged = try StagingEntry(temporary, handle: file)
        defer { staged.cleanUp() }
        try file.write(contentsOf: data)
        var preserved = true
        if expected != nil {
            let permissions = try LocalFiles.metadata(target).st_mode & 0o777
            let modeResult = fchmod(fd, permissions)
            if modeResult != 0 && remote == nil && ![ENOTSUP, EINVAL, EPERM].contains(errno) {
                throw LocalFiles.error()
            }
            var written = stat()
            preserved = modeResult == 0 && fstat(fd, &written) == 0 && written.st_mode & 0o777 == permissions
        }
        try file.synchronize()
        try staged.detach()
        try file.close()
        try publish(temporary, to: target, replacing: expected)
        return preserved
    }

    /// Resolve intermediate creation components relative to open directory
    /// descriptors. A newly introduced symlink cannot redirect a batch write.
    static func create(_ path: String, under root: URL, folder: Bool) throws {
        guard FileScheduler.validPath(path) else { throw ActionFailure.rejected("相对路径无效。") }
        let components = path.components(separatedBy: "/")
        let flags = O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        var parent = open(root.path, flags)
        guard parent >= 0 else { throw LocalFiles.error() }
        defer { close(parent) }
        for component in components.dropLast() {
            if mkdirat(parent, component, 0o755) < 0 && errno != EEXIST { throw LocalFiles.error() }
            let next = openat(parent, component, flags)
            guard next >= 0 else { throw LocalFiles.error() }
            close(parent)
            parent = next
        }
        guard let name = components.last else { throw changed }
        if folder {
            guard mkdirat(parent, name, 0o755) == 0 else { throw LocalFiles.error() }
        } else {
            let fd = openat(parent, name, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o644)
            guard fd >= 0 else { throw LocalFiles.error() }
            close(fd)
        }
    }

    static func verifyPrefix(_ offset: CopyOffset, input: URL, target: URL) throws {
        let source = offset.temporaryID.source
        let parent = target.deletingLastPathComponent()
        guard offset.temporary.deletingLastPathComponent().standardizedFileURL.path == parent.standardizedFileURL.path,
              offset.temporary.lastPathComponent.hasPrefix(".folio-"),
              try LocalFiles.resource(at: parent, source: source).id == offset.parentID,
              try LocalFiles.resource(at: offset.temporary, source: source).id == offset.temporaryID,
              try LocalFiles.version(at: input) == offset.sourceVersion,
              try digest(input, length: offset.count) == offset.digest,
              try digest(offset.temporary, length: offset.count) == offset.digest
        else { throw changed }
    }

    /// Publish from the same volume only after byte verification, preserving
    /// the descriptor across pauses. A recovered copy never deletes its source.
    @concurrent
    static func copy(_ input: URL, to target: URL, job: ScheduledFileJob, index: Int,
                     scheduler: FileScheduler) async throws -> Bool {
        let item = job.record.job.items[index]
        let source = item.source.id.source
        let originalVersion = try LocalFiles.version(at: input)
        let fd = open(input.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw LocalFiles.error() }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? reader.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              LocalFiles.version(info) == originalVersion,
              job.versions[index] == originalVersion else { throw changed }
        let parent = target.deletingLastPathComponent()
        let parentID = try LocalFiles.resource(at: parent, source: source).id
        let offset = job.offsets[index]
        if let offset { try verifyPrefix(offset, input: input, target: target) }
        let temporary = offset?.temporary ?? staging(at: target)
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW
        let out = open(temporary.path, offset == nil ? flags | O_CREAT | O_EXCL : flags, 0o600)
        guard out >= 0 else { throw LocalFiles.error() }
        let writer = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        defer { try? writer.close() }
        var staged = try StagingEntry(temporary, handle: writer)
        // Do not take ownership of cleanup for a resumed path until we prove
        // the opened descriptor matches the checkpoint's recorded identity.
        var keep = offset != nil
        defer { if !keep { staged.cleanUp() } }
        var total = UInt64(0)
        var hash = SHA256()
        if let offset {
            let resumed = try staged.verifyAndRefresh()
            guard LocalFiles.identity(resumed, path: LocalFiles.path(of: temporary)) == offset.temporaryID.objectID else {
                throw changed
            }
            keep = false
            while total < offset.count {
                guard let prefix = try reader.read(upToCount: Int(min(1 << 20, offset.count - total))),
                      !prefix.isEmpty else { throw changed }
                hash.update(data: prefix)
                total += UInt64(prefix.count)
            }
            try writer.truncate(atOffset: total)
            try writer.seek(toOffset: total)
        }
        var last = ProcessInfo.processInfo.systemUptime
        var checkpoint = total
        do {
            while total < UInt64(info.st_size) {
                let count = try await scheduler.allowance(job.id, maximum: min(1 << 20, Int(info.st_size) - Int(total)))
                guard let bytes = try reader.read(upToCount: count), !bytes.isEmpty else { throw changed }
                hash.update(data: bytes)
                try writer.write(contentsOf: bytes)
                total += UInt64(bytes.count)
                let now = ProcessInfo.processInfo.systemUptime
                if total < UInt64(info.st_size), total - checkpoint >= 8 << 20 || now - last >= 0.15 {
                    try writer.synchronize()
                    let current = try staged.verifyAndRefresh()
                    let currentID = FolioResourceID.with {
                        $0.source = source
                        $0.objectID = LocalFiles.identity(current, path: LocalFiles.path(of: temporary))
                    }
                    let offset = CopyOffset(temporary: temporary, temporaryID: currentID, parentID: parentID,
                                            sourceVersion: originalVersion, count: total, digest: Data(hash.finalize()))
                    try await scheduler.progress(job.id, index: index, offset: offset)
                    checkpoint = total
                    last = now
                }
            }
            try writer.synchronize()
            let digest = Data(hash.finalize())
            guard try Self.digest(temporary) == digest, try Self.digest(input) == digest,
                  try LocalFiles.version(at: input) == originalVersion else { throw changed }
            let permissions = info.st_mode & 0o777
            var written = stat()
            let preserved = fchmod(out, permissions) == 0 && fstat(out, &written) == 0 && written.st_mode & 0o777 == permissions
            _ = try await scheduler.allowance(job.id, maximum: 0)
            guard try LocalFiles.version(at: input) == originalVersion,
                  try LocalFiles.resource(at: parent, source: source).id == parentID else { throw changed }
            try staged.detach()
            try writer.close()
            try publish(temporary, to: target, replacing: job.choices[index] == .replace ? job.existing[index] : nil)
            return preserved
        } catch {
            if checkpoint > 0, await scheduler.stopping { keep = true }
            throw error
        }
    }
}
