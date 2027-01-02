import CryptoKit
import Darwin
import Foundation
import os

/// Thread-safe bridge between `FileScheduler` and blocking native `copyfile(3)` callbacks
/// for pause, cancellation, and global/per-job bandwidth throttling without blocking the
/// Swift Concurrency cooperative pool.
final class TransferThrottle: @unchecked Sendable {
    private struct JobState {
        var paused = false
        var cancelled = false
        var limit: UInt64 = 0
        var budget: TimeInterval = 0
    }

    private struct State {
        var stopping = false
        var globalLimit: UInt64 = 0
        var sharedBudget: TimeInterval = 0
        var jobs: [String: JobState] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func setStopping(_ value: Bool) {
        state.withLock { $0.stopping = value }
    }

    func setGlobalLimit(_ limit: UInt64) {
        state.withLock {
            $0.globalLimit = limit
            $0.sharedBudget = 0
        }
    }

    func setJobLimit(_ limit: UInt64, for jobID: String) {
        state.withLock {
            $0.jobs[jobID, default: JobState()].limit = limit
            $0.jobs[jobID]?.budget = 0
        }
    }

    func setPaused(_ paused: Bool, for jobID: String) {
        state.withLock {
            $0.jobs[jobID, default: JobState()].paused = paused
        }
    }

    func setCancelled(_ cancelled: Bool, for jobID: String) {
        state.withLock {
            $0.jobs[jobID, default: JobState()].cancelled = cancelled
        }
    }

    func register(jobID: String, limit: UInt64, paused: Bool) {
        state.withLock {
            $0.jobs[jobID] = JobState(paused: paused, cancelled: false, limit: limit, budget: 0)
        }
    }

    func unregister(jobID: String) {
        state.withLock {
            _ = $0.jobs.removeValue(forKey: jobID)
        }
    }

    func effectiveLimit(for jobID: String) -> UInt64 {
        state.withLock { state in
            let global = state.globalLimit
            let individual = state.jobs[jobID]?.limit ?? 0
            if global > 0 && individual > 0 { return min(global, individual) }
            return max(global, individual)
        }
    }

    func isActive(jobID: String) -> Bool {
        state.withLock { state in
            guard !state.stopping else { return false }
            return state.jobs[jobID]?.cancelled != true
        }
    }

    /// Blocks the calling transfer thread while paused or waiting for rate budget.
    /// Returns `false` if cancelled or stopping.
    func wait(jobID: String, bytes: UInt64, isTaskCancelled: () -> Bool) -> Bool {
        var remainingBytes = bytes
        while true {
            if isTaskCancelled() { return false }
            let now = ProcessInfo.processInfo.systemUptime
            let toCharge = remainingBytes
            let action: (cancelled: Bool, sleep: TimeInterval, charged: Bool) = state.withLock { state in
                guard !state.stopping, state.jobs[jobID]?.cancelled != true else {
                    return (true, 0, false)
                }
                if state.jobs[jobID]?.paused == true {
                    return (false, 0.03, false)
                }
                let global = state.globalLimit
                let individual = state.jobs[jobID]?.limit ?? 0
                var didCharge = false
                if toCharge > 0 {
                    if global > 0 {
                        let base = max(now, state.sharedBudget)
                        state.sharedBudget = base + Double(toCharge) / Double(global)
                    }
                    if individual > 0 {
                        var job = state.jobs[jobID, default: JobState()]
                        let base = max(now, job.budget)
                        job.budget = base + Double(toCharge) / Double(individual)
                        state.jobs[jobID] = job
                    }
                    didCharge = true
                }
                let next = max(global > 0 ? state.sharedBudget : 0,
                               individual > 0 ? (state.jobs[jobID]?.budget ?? 0) : 0)
                if next > now {
                    return (false, min(0.03, next - now), didCharge)
                }
                return (false, 0, didCharge)
            }
            if action.charged { remainingBytes = 0 }
            if action.cancelled { return false }
            if action.sleep > 0 {
                Thread.sleep(forTimeInterval: action.sleep)
                continue
            }
            return true
        }
    }
}

enum FileTransfer {
    static let changed = ActionFailure.rejected("文件或目标位置已更改，已停止操作。")
    static let verificationFailed = ActionFailure.rejected("副本内容校验失败，已停止发布。")

    #if DEBUG
    static let beforeVerifyForTesting = OSAllocatedUnfairLock<[String: @Sendable (URL, URL) throws -> Void]>(initialState: [:])
    #endif

    private static let transferQueue = DispatchQueue(
        label: "cn.bixlab.Folio.fileTransfer",
        qos: .userInitiated,
        attributes: .concurrent
    )

    struct CopyResult: Sendable {
        let preserved: Bool
        let cloned: Bool
    }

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

    /// Publishes `work` to `target` only when `target` is vacant (or is the same entry
    /// in a case-only rename on a case-insensitive volume). Returns `false` if occupied.
    static func publishIfVacant(_ work: URL, to target: URL) throws -> Bool {
        try Task.checkCancellation()
        if let entry = try NetworkVolumes.check(target, writing: true) {
            if (try? LocalFiles.metadata(target)) != nil { return false }
            try NetworkFileSafety.publish(work, to: target, expected: nil, volume: entry)
            return true
        }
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

    /// Copies a regular file or directory to `target` using macOS native `clonefile(2)`
    /// (for same-volume APFS CoW when unthrottled) or `copyfile(3)` with live progress,
    /// pause/throttle, cancellation, and filesystem-aware metadata preservation.
    /// When `verify` is true, reads back the staged copy against the source before publish.
    static func copy(_ input: URL, to target: URL, job: ScheduledFileJob, index: Int,
                     throttle: TransferThrottle,
                     verify: Bool = false,
                     expectedSourceVersion: String? = nil,
                     onProgress: @escaping @Sendable (UInt64) -> Void,
                     onVerifyStart: (@Sendable (UInt64) async -> Void)? = nil,
                     onVerifyProgress: (@Sendable (UInt64) -> Void)? = nil) async throws -> CopyResult {
        let srcInfo = try LocalFiles.metadata(input)
        let kind = srcInfo.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else { throw DirectoryFailure(.unsupported) }
        let isDirectory = kind == S_IFDIR
        let targetParent = target.deletingLastPathComponent()
        let parentInfo = try LocalFiles.metadata(targetParent)
        let targetCaps = VolumeCapabilities.of(targetParent)
        let sameVolume = srcInfo.st_dev == parentInfo.st_dev
        let replacing = job.choices[index] == .replace ? job.existing[index] : nil
        if isDirectory { guard replacing == nil else { throw changed } }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let jobID = job.id
        let temporary = staging(at: target)

        // Stage via native clonefile/copyfile on a dedicated blocking queue so Swift
        // Concurrency threads are never blocked, then publish back in the caller's Swift
        // Task so @TaskLocal (e.g. NetworkFileSafety.replacement) and Task cancellation work.
        let stagedResult: (staged: StagingEntry, preserved: Bool, cloned: Bool) =
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    transferQueue.async {
                        do {
                            let result = try stageNativeCopy(
                                input: input,
                                srcInfo: srcInfo,
                                isDirectory: isDirectory,
                                temporary: temporary,
                                sameVolume: sameVolume,
                                targetCaps: targetCaps,
                                jobID: jobID,
                                throttle: throttle,
                                isTaskCancelled: { cancelled.withLock { $0 } },
                                onProgress: onProgress
                            )
                            continuation.resume(returning: result)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }

        var staged = stagedResult.staged
        defer { staged.cleanUp() }
        try Task.checkCancellation()

        if verify {
            #if DEBUG
            let hookKey = input.standardizedFileURL.path
            if let hook = beforeVerifyForTesting.withLock({ $0[hookKey] }) {
                try hook(input, temporary)
            }
            #endif
            let totalBytes = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt64, Error>) in
                    transferQueue.async {
                        do {
                            let bytes = try verificationBytes(
                                at: input,
                                jobID: jobID,
                                throttle: throttle,
                                isTaskCancelled: { cancelled.withLock { $0 } }
                            )
                            continuation.resume(returning: bytes)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
            await onVerifyStart?(totalBytes)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    transferQueue.async {
                        do {
                            try verifyStagedContent(
                                source: input,
                                staged: temporary,
                                expectedSourceVersion: expectedSourceVersion,
                                jobID: jobID,
                                throttle: throttle,
                                isTaskCancelled: { cancelled.withLock { $0 } },
                                onProgress: onVerifyProgress
                            )
                            continuation.resume()
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }

        try Task.checkCancellation()
        try publish(temporary, to: target, replacing: replacing)
        staged.disarm()
        return CopyResult(preserved: stagedResult.preserved, cloned: stagedResult.cloned)
    }

    static func verificationBytes(at url: URL, jobID: String, throttle: TransferThrottle,
                                  isTaskCancelled: () -> Bool) throws -> UInt64 {
        guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
            throw CancellationError()
        }
        let info = try LocalFiles.metadata(url)
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            return UInt64(max(0, info.st_size))
        case S_IFDIR:
            var total: UInt64 = 0
            for name in try LocalFiles.names(in: url) {
                total &+= try verificationBytes(
                    at: url.appending(component: name, directoryHint: .notDirectory),
                    jobID: jobID,
                    throttle: throttle,
                    isTaskCancelled: isTaskCancelled
                )
            }
            return total
        case S_IFLNK:
            return 0
        default:
            throw DirectoryFailure(.unsupported)
        }
    }

    private final class VerifyProgressTracker {
        static let maxChunk = 1 << 20
        var verifiedBytes: UInt64 = 0
        var lastReportedTime: TimeInterval = 0
        var lastReportedBytes: UInt64 = 0
        var srcBuf: [UInt8] = []
        var dstBuf: [UInt8] = []
        let onProgress: ((UInt64) -> Void)?

        init(onProgress: ((UInt64) -> Void)?) {
            self.onProgress = onProgress
        }

        func ensureBuffers() {
            if srcBuf.isEmpty {
                srcBuf = [UInt8](repeating: 0, count: Self.maxChunk)
                dstBuf = [UInt8](repeating: 0, count: Self.maxChunk)
            }
        }

        func advance(by delta: UInt64, force: Bool = false) {
            verifiedBytes &+= delta
            guard let onProgress else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if force || lastReportedBytes == 0 || now - lastReportedTime >= 0.12 ||
                verifiedBytes - lastReportedBytes >= (4 << 20) {
                lastReportedTime = now
                lastReportedBytes = verifiedBytes
                onProgress(verifiedBytes)
            }
        }
    }

    static func verifyStagedContent(
        source: URL,
        staged: URL,
        expectedSourceVersion: String? = nil,
        jobID: String,
        throttle: TransferThrottle,
        isTaskCancelled: () -> Bool,
        onProgress: ((UInt64) -> Void)? = nil
    ) throws {
        guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
            throw CancellationError()
        }
        let tracker = VerifyProgressTracker(onProgress: onProgress)
        try verifyTreeContent(
            from: source,
            to: staged,
            jobID: jobID,
            throttle: throttle,
            isTaskCancelled: isTaskCancelled,
            tracker: tracker
        )
        if let expectedSourceVersion, try LocalFiles.version(at: source) != expectedSourceVersion {
            throw changed
        }
        tracker.advance(by: 0, force: true)
    }

    private static func verifyTreeContent(
        from source: URL,
        to staged: URL,
        jobID: String,
        throttle: TransferThrottle,
        isTaskCancelled: () -> Bool,
        tracker: VerifyProgressTracker
    ) throws {
        guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
            throw CancellationError()
        }
        let lhs = try LocalFiles.metadata(source)
        let rhs = try LocalFiles.metadata(staged)
        guard lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT else { throw verificationFailed }
        switch lhs.st_mode & S_IFMT {
        case S_IFDIR:
            let names = try LocalFiles.names(in: source)
            guard try Set(names) == Set(LocalFiles.names(in: staged)) else { throw verificationFailed }
            for name in names.sorted() {
                try verifyTreeContent(
                    from: source.appending(component: name, directoryHint: .notDirectory),
                    to: staged.appending(component: name, directoryHint: .notDirectory),
                    jobID: jobID,
                    throttle: throttle,
                    isTaskCancelled: isTaskCancelled,
                    tracker: tracker
                )
            }
        case S_IFREG:
            try verifyRegularFile(
                source: source,
                staged: staged,
                jobID: jobID,
                throttle: throttle,
                isTaskCancelled: isTaskCancelled,
                tracker: tracker
            )
        case S_IFLNK:
            let files = FileManager.default
            guard try files.destinationOfSymbolicLink(atPath: source.path) ==
                files.destinationOfSymbolicLink(atPath: staged.path) else {
                throw verificationFailed
            }
        default:
            throw DirectoryFailure(.unsupported)
        }
    }

    private static func verifyRegularFile(
        source: URL,
        staged: URL,
        jobID: String,
        throttle: TransferThrottle,
        isTaskCancelled: () -> Bool,
        tracker: VerifyProgressTracker
    ) throws {
        let srcFD = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard srcFD >= 0 else { throw LocalFiles.error() }
        defer { close(srcFD) }

        let dstFD = open(staged.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard dstFD >= 0 else { throw LocalFiles.error() }
        defer { close(dstFD) }

        // Best-effort flush and cache bypass so read-back inspects persisted bytes.
        _ = fsync(dstFD)
        _ = fcntl(srcFD, F_NOCACHE, 1)
        _ = fcntl(dstFD, F_NOCACHE, 1)

        var srcInfo = stat()
        var dstInfo = stat()
        guard fstat(srcFD, &srcInfo) == 0, fstat(dstFD, &dstInfo) == 0 else { throw LocalFiles.error() }
        guard srcInfo.st_mode & S_IFMT == S_IFREG, dstInfo.st_mode & S_IFMT == S_IFREG,
              srcInfo.st_size == dstInfo.st_size else {
            throw verificationFailed
        }

        let expectedSize = UInt64(max(0, srcInfo.st_size))
        if expectedSize > 0 {
            tracker.ensureBuffers()
            var remaining = expectedSize

            while remaining > 0 {
                let rateLimit = throttle.effectiveLimit(for: jobID)
                let targetChunk = rateLimit > 0
                    ? Int(min(UInt64(VerifyProgressTracker.maxChunk), max(16 << 10, rateLimit / 8)))
                    : VerifyProgressTracker.maxChunk
                let toRead = Int(min(remaining, UInt64(targetChunk)))

                let srcCount = try readFull(fd: srcFD, buffer: &tracker.srcBuf, count: toRead, isTaskCancelled: isTaskCancelled)
                let dstCount = try readFull(fd: dstFD, buffer: &tracker.dstBuf, count: toRead, isTaskCancelled: isTaskCancelled)
                guard srcCount == toRead, dstCount == toRead else { throw verificationFailed }
                let equal = tracker.srcBuf.withUnsafeBytes { sPtr in
                    tracker.dstBuf.withUnsafeBytes { dPtr in
                        memcmp(sPtr.baseAddress!, dPtr.baseAddress!, toRead) == 0
                    }
                }
                guard equal else { throw verificationFailed }

                remaining -= UInt64(toRead)
                tracker.advance(by: UInt64(toRead))

                guard throttle.wait(jobID: jobID, bytes: UInt64(toRead), isTaskCancelled: isTaskCancelled) else {
                    throw CancellationError()
                }
            }
        }

        // Confirm neither file grew past the checked length (handling EINTR and cancellation).
        var trailing: [UInt8] = [0]
        if try readFull(fd: srcFD, buffer: &trailing, count: 1, isTaskCancelled: isTaskCancelled) != 0 ||
            readFull(fd: dstFD, buffer: &trailing, count: 1, isTaskCancelled: isTaskCancelled) != 0 {
            throw verificationFailed
        }
    }

    private static func readFull(fd: Int32, buffer: inout [UInt8], count: Int,
                                 isTaskCancelled: () -> Bool) throws -> Int {
        var total = 0
        while total < count {
            if isTaskCancelled() { throw CancellationError() }
            let n = buffer.withUnsafeMutableBytes { ptr -> Int in
                let base = ptr.baseAddress!.advanced(by: total)
                return Darwin.read(fd, base, count - total)
            }
            if n > 0 {
                total += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw LocalFiles.error()
            }
        }
        return total
    }

    private final class CopyCallbackContext {
        let jobID: String
        let throttle: TransferThrottle
        let isTaskCancelled: () -> Bool
        let onProgress: (UInt64) -> Void
        var currentFileCopied: UInt64 = 0
        var totalCopied: UInt64 = 0
        var lastReportedTime: TimeInterval = 0
        var lastReportedBytes: UInt64 = 0
        var metadataDegraded = false
        var abortedByCancellation = false
        var dataError: Int32 = 0

        init(jobID: String, throttle: TransferThrottle, isTaskCancelled: @escaping () -> Bool,
             onProgress: @escaping (UInt64) -> Void) {
            self.jobID = jobID
            self.throttle = throttle
            self.isTaskCancelled = isTaskCancelled
            self.onProgress = onProgress
        }
    }

    private static let copyCallback: copyfile_callback_t = { what, stage, state, _, _, rawContext in
        guard let rawContext else { return COPYFILE_CONTINUE }
        let ctx = Unmanaged<CopyCallbackContext>.fromOpaque(rawContext).takeUnretainedValue()

        if stage == COPYFILE_ERR {
            let err = errno
            // Only tolerate non-fatal metadata/xattr errors on volumes with restricted semantics.
            // Never swallow file/directory creation, read, permission, or invalid-name errors.
            if (what == COPYFILE_COPY_XATTR || what == COPYFILE_RECURSE_DIR_CLEANUP) &&
                [ENOTSUP, EINVAL, EPERM, EACCES, EROFS].contains(err) {
                ctx.metadataDegraded = true
                return COPYFILE_CONTINUE
            }
            ctx.dataError = err
            return COPYFILE_QUIT
        }

        if (what == COPYFILE_RECURSE_FILE || what == COPYFILE_RECURSE_DIR) && stage == COPYFILE_START {
            if what == COPYFILE_RECURSE_FILE { ctx.currentFileCopied = 0 }
            if !ctx.throttle.wait(jobID: ctx.jobID, bytes: 0, isTaskCancelled: ctx.isTaskCancelled) {
                ctx.abortedByCancellation = true
                return COPYFILE_QUIT
            }
            return COPYFILE_CONTINUE
        }

        if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS, let state {
            var copied: off_t = 0
            if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0, copied >= 0 {
                let value = UInt64(copied)
                let delta = value >= ctx.currentFileCopied ? value - ctx.currentFileCopied : value
                ctx.currentFileCopied = value
                ctx.totalCopied += delta

                let now = ProcessInfo.processInfo.systemUptime
                if ctx.lastReportedBytes == 0 || now - ctx.lastReportedTime >= 0.12 ||
                    ctx.totalCopied - ctx.lastReportedBytes >= (4 << 20) {
                    ctx.lastReportedTime = now
                    ctx.lastReportedBytes = ctx.totalCopied
                    ctx.onProgress(ctx.totalCopied)
                }

                if !ctx.throttle.wait(jobID: ctx.jobID, bytes: delta, isTaskCancelled: ctx.isTaskCancelled) {
                    ctx.abortedByCancellation = true
                    return COPYFILE_QUIT
                }
            }
        }
        return COPYFILE_CONTINUE
    }

    private static func stageNativeCopy(
        input: URL,
        srcInfo: stat,
        isDirectory: Bool,
        temporary: URL,
        sameVolume: Bool,
        targetCaps: VolumeCapabilities,
        jobID: String,
        throttle: TransferThrottle,
        isTaskCancelled: @escaping () -> Bool,
        onProgress: @escaping (UInt64) -> Void
    ) throws -> (staged: StagingEntry, preserved: Bool, cloned: Bool) {
        guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
            throw CancellationError()
        }

        var staged: StagingEntry?
        var succeeded = false
        defer { if !succeeded { staged?.cleanUp() } }

        let rateLimit = throttle.effectiveLimit(for: jobID)
        var cloned = false
        var metadataDegraded = false

        // Fast path: APFS/volume-native CoW clone for regular files when same volume and unthrottled.
        // Directories use copyfile(COPYFILE_RECURSIVE | COPYFILE_CLONE) per `man 2 clonefile` guidance
        // so each child file gets CoW cloning while preserving ACLs, progress, and cancellation.
        if !isDirectory && sameVolume && targetCaps.supportsClone && rateLimit == 0 {
            var cloneFlags = UInt32(CLONE_NOFOLLOW)
            if targetCaps.supportsACL { cloneFlags |= UInt32(CLONE_ACL) }
            if clonefile(input.path, temporary.path, cloneFlags) == 0 {
                staged = try StagingEntry(temporary)
                cloned = true
            } else if ![ENOTSUP, EXDEV, EINVAL, EACCES, EPERM].contains(errno) {
                throw LocalFiles.error()
            }
        }

        if !cloned {
            guard let cfState = copyfile_state_alloc() else { throw DirectoryFailure(.io) }
            defer { copyfile_state_free(cfState) }

            let context = CopyCallbackContext(
                jobID: jobID,
                throttle: throttle,
                isTaskCancelled: isTaskCancelled,
                onProgress: onProgress
            )
            let contextPointer = Unmanaged.passUnretained(context).toOpaque()
            let cbPointer = unsafeBitCast(copyCallback, to: UnsafeRawPointer.self)
            copyfile_state_set(cfState, UInt32(COPYFILE_STATE_STATUS_CB), cbPointer)
            copyfile_state_set(cfState, UInt32(COPYFILE_STATE_STATUS_CTX), contextPointer)

            if rateLimit > 0 {
                // Use smaller chunks under throttling so pause/cancel and rate updates feel immediate.
                var blockSize = UInt32(min(1 << 20, max(16 << 10, rateLimit / 8)))
                copyfile_state_set(cfState, UInt32(COPYFILE_STATE_BSIZE), &blockSize)
            }

            var flags: copyfile_flags_t = copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT | COPYFILE_NOFOLLOW)
            if targetCaps.supportsNativeXattr {
                flags |= copyfile_flags_t(COPYFILE_XATTR)
            }
            if targetCaps.supportsACL {
                flags |= copyfile_flags_t(COPYFILE_ACL)
            }
            if sameVolume && rateLimit == 0 && targetCaps.supportsClone {
                flags |= copyfile_flags_t(COPYFILE_CLONE)
            }
            if isDirectory {
                flags |= copyfile_flags_t(COPYFILE_RECURSIVE)
            } else {
                flags |= copyfile_flags_t(COPYFILE_EXCL)
            }

            // Ensure staging cleanup covers any partially created temporary file/directory.
            defer {
                if staged == nil {
                    if let created = try? StagingEntry(temporary) {
                        created.cleanUp()
                    }
                }
            }

            let rc = copyfile(input.path, temporary.path, cfState, flags)
            if rc != 0 {
                let err = context.dataError != 0 ? context.dataError : errno
                if context.abortedByCancellation || isTaskCancelled() || !throttle.isActive(jobID: jobID) {
                    throw CancellationError()
                }
                errno = err
                throw LocalFiles.error()
            }

            staged = try StagingEntry(temporary)
            metadataDegraded = context.metadataDegraded

            var wasCloned = false
            if copyfile_state_get(cfState, UInt32(COPYFILE_STATE_WAS_CLONED), &wasCloned) == 0 && wasCloned {
                cloned = true
            }
        }

        // Wait if paused/cancelled just before returning staged output for publication.
        guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
            throw CancellationError()
        }

        let preserved: Bool
        if cloned {
            preserved = true
        } else {
            preserved = !metadataDegraded && permissionsMatch(source: input, srcInfo: srcInfo,
                                                              destination: temporary)
        }

        guard let readyStage = staged else { throw DirectoryFailure(.io) }
        succeeded = true
        return (readyStage, preserved, cloned)
    }

    private static func permissionsMatch(source: URL, srcInfo: stat, destination: URL) -> Bool {
        if srcInfo.st_mode & S_IFMT == S_IFREG {
            guard let dstInfo = try? LocalFiles.metadata(destination) else { return false }
            return (srcInfo.st_mode & 0o777) == (dstInfo.st_mode & 0o777)
        }
        guard srcInfo.st_mode & S_IFMT == S_IFDIR else { return true }
        return directoryModesMatch(source, destination)
    }

    private static func directoryModesMatch(_ from: URL, _ to: URL) -> Bool {
        guard let lhs = try? LocalFiles.metadata(from),
              let rhs = try? LocalFiles.metadata(to) else { return false }
        let kind = lhs.st_mode & S_IFMT
        if kind == S_IFREG {
            return (lhs.st_mode & 0o777) == (rhs.st_mode & 0o777)
        }
        if kind == S_IFDIR {
            guard (lhs.st_mode & 0o777) == (rhs.st_mode & 0o777) else { return false }
            guard let names = try? LocalFiles.names(in: from) else { return false }
            for name in names {
                if !directoryModesMatch(from.appending(path: name), to.appending(path: name)) {
                    return false
                }
            }
        }
        return true
    }
}
