import Darwin
import Foundation
import os

enum FileTransfer {
    static let changed = ActionFailure.rejected("文件或目标位置已更改，已停止操作。")
    static let verificationFailed = ActionFailure.rejected("副本内容校验失败，已停止发布。")

    #if DEBUG
    static let beforeVerifyForTesting = OSAllocatedUnfairLock<[String: @Sendable (URL, URL) throws -> Void]>(initialState: [:])
    #endif

    struct CopyResult: Sendable {
        let preserved: Bool
        let cloned: Bool
    }

    static func staging(at output: URL) -> URL {
        output.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString).tmp")
    }

    /// Lightweight guard for a private `.folio-<UUID>.tmp` staging file or directory.
    /// On filesystems with persistent object IDs (APFS/HFS+), verifies identity before
    /// deleting so an externally replaced entry at the same name is never unlinked.
    /// On non-persistent volumes (exFAT/FAT32), matches the private staging prefix and kind.
    struct StagingEntry: Sendable {
        private let url: URL
        private let isDirectory: Bool
        private let persistentIdentity: Bool
        private let identity: String?
        private var armed = true

        init(_ url: URL) throws {
            self.url = url
            let info = try LocalFiles.metadata(url)
            isDirectory = info.st_mode & S_IFMT == S_IFDIR
            let caps = VolumeCapabilities.of(url)
            persistentIdentity = caps.supportsPersistentObjectIDs
            identity = persistentIdentity ? LocalFiles.objectIdentity(info, path: LocalFiles.path(of: url)) : nil
        }

        mutating func disarm() {
            armed = false
        }

        func cleanUp() {
            guard armed else { return }
            let path = LocalFiles.path(of: url)
            guard let observed = try? LocalFiles.metadata(url) else { return }
            if persistentIdentity, let identity {
                guard LocalFiles.objectIdentity(observed, path: path) == identity else { return }
            } else {
                let name = url.lastPathComponent
                guard (name.hasPrefix(".folio-") || UUID(uuidString: name) != nil),
                      (observed.st_mode & S_IFMT == S_IFDIR) == isDirectory else { return }
            }
            if isDirectory { try? FileManager.default.removeItem(at: url) }
            else { unlink(url.path) }
        }
    }

    /// Async publish that keeps blocking POSIX calls on `BlockingIO.transfer` while preserving
    /// `@TaskLocal NetworkFileSafety.replacement` and awaiting non-blocking FTP verification.
    static func publishAsync(_ work: URL, to target: URL, replacing expected: String? = nil) async throws {
        guard let expected else {
            guard try await publishIfVacantAsync(work, to: target) else {
                throw ActionFailure.rejected("目标位置已有同名项目。")
            }
            return
        }
        try Task.checkCancellation()
        if let entry = try await BlockingIO.run(queue: .transfer, { try NetworkVolumes.check(target, writing: true) }) {
            return try await NetworkFileSafety.publish(work, to: target, expected: expected, volume: entry)
        }
        try await BlockingIO.run(queue: .transfer) {
            try publishLocal(work, to: target, replacing: expected)
        }
    }

    static func publishIfVacantAsync(_ work: URL, to target: URL) async throws -> Bool {
        try Task.checkCancellation()
        if let entry = try await BlockingIO.run(queue: .transfer, { try NetworkVolumes.check(target, writing: true) }) {
            let occupied = await BlockingIO.run(queue: .transfer) {
                (try? LocalFiles.metadata(target)) != nil
            }
            if occupied { return false }
            try await NetworkFileSafety.publish(work, to: target, expected: nil, volume: entry)
            return true
        }
        return try await BlockingIO.run(queue: .transfer) {
            try publishIfVacantLocal(work, to: target)
        }
    }

    @discardableResult
    static func writeAsync(_ data: Data, to target: URL, replacing expected: String? = nil) async throws -> Bool {
        let prepared = try await BlockingIO.run(queue: .transfer) { () -> (URL, StagingEntry, Bool) in
            try BlockingIO.checkCancellation()
            let remote = try NetworkVolumes.check(target, writing: true)
            let targetCaps = VolumeCapabilities.of(target)
            let temporary = staging(at: target)
            let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw LocalFiles.error() }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let staged = try StagingEntry(temporary)
            var handoff = false
            defer {
                try? file.close()
                if !handoff { staged.cleanUp() }
            }
            try file.write(contentsOf: data)
            var preserved = true
            if expected != nil {
                let permissions = try LocalFiles.metadata(target).st_mode & 0o777
                let modeResult = fchmod(fd, permissions)
                if modeResult != 0 && remote == nil && targetCaps.supportsPermissions &&
                    ![ENOTSUP, EINVAL, EPERM].contains(errno) {
                    throw LocalFiles.error()
                }
                var written = stat()
                preserved = targetCaps.supportsPermissions && modeResult == 0 &&
                    fstat(fd, &written) == 0 && written.st_mode & 0o777 == permissions
            }
            try file.synchronize()
            try file.close()
            handoff = true
            return (temporary, staged, preserved)
        }
        var staged = prepared.1
        do {
            try await publishAsync(prepared.0, to: target, replacing: expected)
            staged.disarm()
            return prepared.2
        } catch {
            let cleanup = staged
            await BlockingIO.runNoThrow(queue: .transfer) { cleanup.cleanUp() }
            throw error
        }
    }

    static func publish(_ work: URL, to target: URL, replacing expected: String? = nil) throws {
        guard let expected else {
            guard try publishIfVacant(work, to: target) else { throw ActionFailure.rejected("目标位置已有同名项目。") }
            return
        }
        try BlockingIO.checkCancellation()
        if let entry = try NetworkVolumes.check(target, writing: true) {
            return try NetworkFileSafety.publishBlocking(work, to: target, expected: expected, volume: entry)
        }
        try publishLocal(work, to: target, replacing: expected)
    }

    private static func publishLocal(_ work: URL, to target: URL, replacing expected: String) throws {
        try BlockingIO.checkCancellation()
        let incoming = try LocalFiles.metadata(work)
        let previous = try LocalFiles.metadata(target)
        guard incoming.st_mode & S_IFMT == S_IFREG, previous.st_mode & S_IFMT == S_IFREG,
              LocalFiles.version(previous) == expected else { throw changed }
        try exchange(work, with: target, incoming: incoming, previous: previous)
    }

    /// Publishes `work` to `target` only when `target` is vacant (or is the same entry
    /// in a case-only rename on a case-insensitive volume). Returns `false` if occupied.
    static func publishIfVacant(_ work: URL, to target: URL) throws -> Bool {
        try BlockingIO.checkCancellation()
        if let entry = try NetworkVolumes.check(target, writing: true) {
            if (try? LocalFiles.metadata(target)) != nil { return false }
            try NetworkFileSafety.publishBlocking(work, to: target, expected: nil, volume: entry)
            return true
        }
        return try publishIfVacantLocal(work, to: target)
    }

    private static func publishIfVacantLocal(_ work: URL, to target: URL) throws -> Bool {
        try BlockingIO.checkCancellation()
        let caps = VolumeCapabilities.of(target)
        if caps.supportsRenameExcl {
            if renamex_np(work.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                return true
            }
            if errno == EEXIST { return false }
            guard [ENOTSUP, EINVAL, ENOSYS].contains(errno) else { throw LocalFiles.error() }
        }
        let incoming = try LocalFiles.metadata(work)
        var existing = stat()
        if lstat(target.path, &existing) == 0 {
            guard isCaseOnlyRename(work, to: target, incoming: incoming, existing: existing, caps: caps) else {
                return false
            }
        } else if errno != ENOENT {
            throw LocalFiles.error()
        }
        guard rename(work.path, target.path) == 0 else { throw LocalFiles.error() }
        return true
    }

    private static func isCaseOnlyRename(_ work: URL, to target: URL, incoming: stat, existing: stat,
                                         caps: VolumeCapabilities) -> Bool {
        guard !caps.isCaseSensitive else { return false }
        let workPath = LocalFiles.path(of: work)
        let targetPath = LocalFiles.path(of: target)
        guard workPath != targetPath,
              incoming.st_mode & S_IFMT == S_IFDIR || incoming.st_nlink == 1,
              LocalFiles.path(of: work.deletingLastPathComponent()) == LocalFiles.path(of: target.deletingLastPathComponent()),
              work.lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame else {
            return false
        }
        return incoming.st_dev == existing.st_dev &&
            incoming.st_ino == existing.st_ino &&
            incoming.st_size == existing.st_size &&
            incoming.st_mode == existing.st_mode &&
            incoming.st_mtimespec.tv_sec == existing.st_mtimespec.tv_sec &&
            incoming.st_mtimespec.tv_nsec == existing.st_mtimespec.tv_nsec
    }

    private static func matches(_ file: URL, _ expected: stat) -> Bool {
        guard let observed = try? LocalFiles.metadata(file) else { return false }
        let path = LocalFiles.path(of: file)
        return LocalFiles.objectIdentity(observed, path: path) == LocalFiles.objectIdentity(expected, path: path) &&
            observed.st_size == expected.st_size &&
            observed.st_mode == expected.st_mode &&
            observed.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec &&
            observed.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec
    }

    static func exchange(_ work: URL, with target: URL, incoming: stat, previous: stat) throws {
        let caps = VolumeCapabilities.of(target)
        let sameInode = incoming.st_dev == previous.st_dev && incoming.st_ino == previous.st_ino
        if caps.supportsRenameSwap && caps.isLocal {
            let swap = UInt32(RENAME_SWAP)
            if renamex_np(work.path, target.path, swap) == 0 {
                // Verify both swapped entries still match expectations; reverse the swap if a
                // concurrent rename raced into `target` between preflight and `RENAME_SWAP`.
                guard matches(target, incoming), matches(work, previous) else {
                    if matches(target, incoming) { _ = renamex_np(work.path, target.path, swap) }
                    throw changed
                }
                guard unlink(work.path) == 0 else { throw LocalFiles.error() }
                return
            }
            let failure = errno
            guard [ENOTSUP, EINVAL, ENOSYS].contains(failure) else {
                errno = failure
                throw LocalFiles.error()
            }
        }
        // POSIX rename(2) is a silent no-op when both paths link to the same inode.
        guard !sameInode else { throw changed }
        do {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: work, backupItemName: nil, options: [])
        } catch {
            // Fallback for volumes where Foundation's replaceItemAt cannot create its
            // internal backup directory; POSIX rename atomically replaces the file.
            guard rename(work.path, target.path) == 0 else { throw LocalFiles.error() }
        }
    }

    @discardableResult
    static func write(_ data: Data, to target: URL, replacing expected: String? = nil) throws -> Bool {
        let remote = try NetworkVolumes.check(target, writing: true)
        let targetCaps = VolumeCapabilities.of(target)
        let temporary = staging(at: target)
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LocalFiles.error() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var staged = try StagingEntry(temporary)
        defer { staged.cleanUp() }
        try file.write(contentsOf: data)
        var preserved = true
        if expected != nil {
            let permissions = try LocalFiles.metadata(target).st_mode & 0o777
            let modeResult = fchmod(fd, permissions)
            if modeResult != 0 && remote == nil && targetCaps.supportsPermissions &&
                ![ENOTSUP, EINVAL, EPERM].contains(errno) {
                throw LocalFiles.error()
            }
            var written = stat()
            preserved = targetCaps.supportsPermissions && modeResult == 0 &&
                fstat(fd, &written) == 0 && written.st_mode & 0o777 == permissions
        }
        try file.synchronize()
        try file.close()
        try publish(temporary, to: target, replacing: expected)
        staged.disarm()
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
            let fd = openat(parent, name, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw LocalFiles.error() }
            close(fd)
        }
    }
}
