import Darwin
import Foundation

extension FileTransfer {
    static let progressReportInterval: TimeInterval = 0.1

    /// Copies a regular file or directory to `target` using macOS native `clonefile(2)`
    /// (for same-volume APFS CoW when unthrottled) or `copyfile(3)` with live progress,
    /// pause/throttle, cancellation, and filesystem-aware metadata preservation.
    /// When `verify` is true, collects a single verification/permission plan and reads back
    /// the staged copy against the source before publish.
    static func copy(_ input: URL, to target: URL, job: ScheduledFileJob, index: Int,
                     throttle: TransferThrottle,
                     verify: Bool = false,
                     expectedSourceVersion: String? = nil,
                     onProgress: @escaping @Sendable (UInt64) -> Void,
                     onVerifyStart: (@Sendable (UInt64) async -> Void)? = nil,
                     onVerifyProgress: (@Sendable (UInt64) -> Void)? = nil) async throws -> CopyResult {
        let jobID = job.id
        let replacing = job.choices[index] == .replace ? job.existing[index] : nil
        let temporary = staging(at: target)

        let stagedResult: (staged: StagingEntry, preserved: Bool, cloned: Bool, metadataDegraded: Bool) =
            try await BlockingIO.run(
                queue: .transfer,
                onCancel: { throttle.broadcast() }
            ) {
                let srcInfo = try LocalFiles.metadata(input)
                let kind = srcInfo.st_mode & S_IFMT
                guard kind == S_IFREG || kind == S_IFDIR else { throw DirectoryFailure(.unsupported) }
                let isDirectory = kind == S_IFDIR
                let targetParent = target.deletingLastPathComponent()
                let parentInfo = try LocalFiles.metadata(targetParent)
                let targetCaps = VolumeCapabilities.of(targetParent)
                let sameVolume = srcInfo.st_dev == parentInfo.st_dev
                if isDirectory { guard replacing == nil else { throw changed } }

                return try stageNativeCopy(
                    input: input,
                    srcInfo: srcInfo,
                    isDirectory: isDirectory,
                    temporary: temporary,
                    sameVolume: sameVolume,
                    targetCaps: targetCaps,
                    jobID: jobID,
                    throttle: throttle,
                    checkPermissions: !verify,
                    isTaskCancelled: { BlockingIO.isCancelled },
                    onProgress: onProgress
                )
            }

        var staged = stagedResult.staged
        var disarmed = false
        defer {
            if !disarmed {
                let entry = staged
                Task { await BlockingIO.runNoThrow(queue: .transfer) { entry.cleanUp() } }
            }
        }
        try Task.checkCancellation()

        var preserved = stagedResult.preserved
        if verify {
            #if DEBUG
            let hookKey = input.standardizedFileURL.path
            if let hook = beforeVerifyForTesting.withLock({ $0[hookKey] }) {
                try await BlockingIO.run(queue: .transfer) {
                    try hook(input, temporary)
                }
            }
            #endif
            let plan = try await BlockingIO.run(
                queue: .transfer,
                onCancel: { throttle.broadcast() }
            ) {
                try collectVerificationPlan(
                    source: input,
                    staged: temporary,
                    jobID: jobID,
                    throttle: throttle,
                    isTaskCancelled: { BlockingIO.isCancelled }
                )
            }
            preserved = stagedResult.cloned || (!stagedResult.metadataDegraded && plan.modesMatched)
            await onVerifyStart?(plan.totalBytes)
            try await BlockingIO.run(
                queue: .transfer,
                onCancel: { throttle.broadcast() }
            ) {
                try verifyPlannedContent(
                    plan,
                    source: input,
                    expectedSourceVersion: expectedSourceVersion,
                    jobID: jobID,
                    throttle: throttle,
                    isTaskCancelled: { BlockingIO.isCancelled },
                    onProgress: onVerifyProgress
                )
            }
        }

        try Task.checkCancellation()
        do {
            try await publishAsync(temporary, to: target, replacing: replacing)
            staged.disarm()
            disarmed = true
            return CopyResult(preserved: preserved, cloned: stagedResult.cloned)
        } catch {
            let entry = staged
            disarmed = true
            await BlockingIO.runNoThrow(queue: .transfer) { entry.cleanUp() }
            throw error
        }
    }

    private final class CopyCallbackContext {
        let jobID: String
        let throttle: TransferThrottle
        let isTaskCancelled: () -> Bool
        let onProgress: (UInt64) -> Void
        var currentFileCopied: UInt64 = 0
        var totalCopied: UInt64 = 0
        var hasReported = false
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

        func report(force: Bool = false) {
            guard totalCopied > 0 || force else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if force || !hasReported || now - lastReportedTime >= FileTransfer.progressReportInterval {
                hasReported = true
                lastReportedTime = now
                lastReportedBytes = totalCopied
                onProgress(totalCopied)
            }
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

                // Pure time-based throttling (~10 Hz) with start-point force to avoid SSD report storms.
                ctx.report()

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
        checkPermissions: Bool,
        isTaskCancelled: @escaping () -> Bool,
        onProgress: @escaping (UInt64) -> Void
    ) throws -> (staged: StagingEntry, preserved: Bool, cloned: Bool, metadataDegraded: Bool) {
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
                if srcInfo.st_size > 0 {
                    onProgress(UInt64(srcInfo.st_size))
                }
            } else if ![ENOTSUP, EXDEV, EINVAL, EACCES, EPERM].contains(errno) {
                throw LocalFiles.error()
            }
        }

        if !cloned && !isDirectory && rateLimit > 0 && rateLimit < 32 << 10 {
            let result = try copyThrottledRegularFile(
                input: input,
                temporary: temporary,
                targetCaps: targetCaps,
                jobID: jobID,
                throttle: throttle,
                isTaskCancelled: isTaskCancelled,
                onProgress: onProgress
            )
            staged = result.staged
            metadataDegraded = result.metadataDegraded
        } else if !cloned {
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
                // macOS copyfile(3) enforces a 4 KiB minimum block size and ignores smaller values.
                var blockSize = UInt32(min(1 << 20, max(4 << 10, rateLimit / 8)))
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

            if context.totalCopied > context.lastReportedBytes {
                context.report(force: true)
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
        } else if checkPermissions {
            preserved = !metadataDegraded && permissionsMatch(source: input, srcInfo: srcInfo,
                                                              destination: temporary)
        } else {
            preserved = !metadataDegraded
        }

        guard let readyStage = staged else { throw DirectoryFailure(.io) }
        succeeded = true
        return (readyStage, preserved, cloned, metadataDegraded)
    }

    /// Fine-grained POSIX copy loop for low-rate throttled regular files (< 32 KiB/s),
    /// because macOS `copyfile(3)` ignores `COPYFILE_STATE_BSIZE` below 4 KiB.
    private static func copyThrottledRegularFile(
        input: URL,
        temporary: URL,
        targetCaps: VolumeCapabilities,
        jobID: String,
        throttle: TransferThrottle,
        isTaskCancelled: @escaping () -> Bool,
        onProgress: @escaping (UInt64) -> Void
    ) throws -> (staged: StagingEntry, metadataDegraded: Bool) {
        let srcFD = open(input.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFD >= 0 else { throw LocalFiles.error() }
        var srcOpen = true
        defer { if srcOpen { close(srcFD) } }

        let dstFD = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard dstFD >= 0 else { throw LocalFiles.error() }
        var dstOpen = true
        defer { if dstOpen { close(dstFD) } }

        let stage = try StagingEntry(temporary)
        var succeeded = false
        defer {
            if dstOpen {
                close(dstFD)
                dstOpen = false
            }
            if srcOpen {
                close(srcFD)
                srcOpen = false
            }
            if !succeeded {
                stage.cleanUp()
            }
        }

        var buffer = [UInt8](repeating: 0, count: 4 << 10)
        var totalCopied: UInt64 = 0
        var hasReported = false
        var lastReportedTime: TimeInterval = 0
        var lastReportedBytes: UInt64 = 0

        func report(force: Bool = false) {
            guard totalCopied > 0 || force else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if force || !hasReported || now - lastReportedTime >= FileTransfer.progressReportInterval {
                hasReported = true
                lastReportedTime = now
                lastReportedBytes = totalCopied
                onProgress(totalCopied)
            }
        }

        while true {
            guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
                throw CancellationError()
            }
            let currentLimit = throttle.effectiveLimit(for: jobID)
            let chunkSize = currentLimit == 0
                ? (1 << 20)
                : Int(min(UInt64(1 << 20), max(1, currentLimit / 16)))
            if buffer.count < chunkSize {
                buffer = [UInt8](repeating: 0, count: chunkSize)
            }
            let bytesRead = try POSIXIO.readFull(
                fd: srcFD,
                buffer: &buffer,
                count: chunkSize,
                isCancelled: isTaskCancelled
            )
            if bytesRead == 0 { break }
            try buffer.withUnsafeBytes { raw in
                try POSIXIO.writeAll(
                    fd: dstFD,
                    buffer: UnsafeRawBufferPointer(rebasing: raw.prefix(bytesRead)),
                    isCancelled: isTaskCancelled
                )
            }
            totalCopied += UInt64(bytesRead)
            report()
            guard throttle.wait(jobID: jobID, bytes: UInt64(bytesRead), isTaskCancelled: isTaskCancelled) else {
                throw CancellationError()
            }
        }

        if totalCopied > lastReportedBytes {
            report(force: true)
        }

        var metadataDegraded = false
        var metaFlags = copyfile_flags_t(COPYFILE_STAT)
        if targetCaps.supportsNativeXattr {
            metaFlags |= copyfile_flags_t(COPYFILE_XATTR)
        }
        if targetCaps.supportsACL {
            metaFlags |= copyfile_flags_t(COPYFILE_ACL)
        }
        if fcopyfile(srcFD, dstFD, nil, metaFlags) != 0 {
            let err = errno
            if metaFlags != copyfile_flags_t(COPYFILE_STAT),
               [ENOTSUP, EINVAL, EPERM, EACCES, EROFS].contains(err) {
                metadataDegraded = true
                if fcopyfile(srcFD, dstFD, nil, copyfile_flags_t(COPYFILE_STAT)) != 0 {
                    let statErr = errno
                    if [ENOTSUP, EINVAL, EPERM, EACCES, EROFS].contains(statErr) {
                        metadataDegraded = true
                    } else {
                        errno = statErr
                        throw LocalFiles.error()
                    }
                }
            } else if [ENOTSUP, EINVAL, EPERM, EACCES, EROFS].contains(err) {
                metadataDegraded = true
            } else {
                errno = err
                throw LocalFiles.error()
            }
        }

        succeeded = true
        return (stage, metadataDegraded)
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
