import CryptoKit
import Darwin
import Foundation

extension FileTransfer {
    struct VerificationPlan: Sendable {
        struct Entry: Sendable {
            let source: URL
            let staged: URL
            let size: UInt64
        }

        let regularFiles: [Entry]
        let totalBytes: UInt64
        let modesMatched: Bool
    }

    static func digest(_ url: URL, length: UInt64? = nil) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw LocalFiles.error() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG else { throw changed }
        var remaining = length ?? UInt64(max(0, info.st_size))
        var hash = SHA256()
        if remaining > 0 {
            let chunkSize = Int(min(remaining, 1 << 20))
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            while remaining > 0 {
                try BlockingIO.checkCancellation()
                let requested = Int(min(remaining, UInt64(buffer.count)))
                let readCount = buffer.withUnsafeMutableBytes { ptr -> Int in
                    while true {
                        let n = Darwin.read(fd, ptr.baseAddress!, requested)
                        if n < 0 && errno == EINTR { continue }
                        return n
                    }
                }
                guard readCount > 0 else {
                    if readCount == 0 { throw changed }
                    throw LocalFiles.error()
                }
                buffer.withUnsafeBytes { ptr in
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: ptr.baseAddress, count: readCount))
                }
                remaining -= UInt64(readCount)
            }
        }
        return Data(hash.finalize())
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

    /// Single-pass tree walk comparing entry kinds, child sets, symlink targets, file sizes,
    /// and POSIX permissions while collecting the flat list of regular files to verify.
    static func collectVerificationPlan(
        source: URL,
        staged: URL,
        jobID: String,
        throttle: TransferThrottle,
        isTaskCancelled: () -> Bool
    ) throws -> VerificationPlan {
        var files: [VerificationPlan.Entry] = []
        var totalBytes: UInt64 = 0
        var modesMatched = true

        func visit(_ lhsURL: URL, _ rhsURL: URL) throws {
            guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
                throw CancellationError()
            }
            let lhs = try LocalFiles.metadata(lhsURL)
            let rhs = try LocalFiles.metadata(rhsURL)
            guard lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT else { throw verificationFailed }
            switch lhs.st_mode & S_IFMT {
            case S_IFDIR:
                if (lhs.st_mode & 0o777) != (rhs.st_mode & 0o777) {
                    modesMatched = false
                }
                let names = try LocalFiles.names(in: lhsURL)
                guard try Set(names) == Set(LocalFiles.names(in: rhsURL)) else { throw verificationFailed }
                for name in names.sorted() {
                    try visit(
                        lhsURL.appending(component: name, directoryHint: .notDirectory),
                        rhsURL.appending(component: name, directoryHint: .notDirectory)
                    )
                }
            case S_IFREG:
                guard lhs.st_size == rhs.st_size else { throw verificationFailed }
                if (lhs.st_mode & 0o777) != (rhs.st_mode & 0o777) {
                    modesMatched = false
                }
                let size = UInt64(max(0, lhs.st_size))
                files.append(.init(source: lhsURL, staged: rhsURL, size: size))
                totalBytes &+= size
            case S_IFLNK:
                let fm = FileManager.default
                guard try fm.destinationOfSymbolicLink(atPath: lhsURL.path) ==
                    fm.destinationOfSymbolicLink(atPath: rhsURL.path) else {
                    throw verificationFailed
                }
            default:
                throw DirectoryFailure(.unsupported)
            }
        }

        try visit(source, staged)
        return VerificationPlan(regularFiles: files, totalBytes: totalBytes, modesMatched: modesMatched)
    }

    private final class VerifyProgressTracker {
        static let maxChunk = 1 << 20
        var verifiedBytes: UInt64 = 0
        var hasReported = false
        var lastReportedTime: TimeInterval = 0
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
            if force || (!hasReported && verifiedBytes > 0) || now - lastReportedTime >= FileTransfer.progressReportInterval {
                hasReported = true
                lastReportedTime = now
                onProgress(verifiedBytes)
            }
        }
    }

    static func verifyPlannedContent(
        _ plan: VerificationPlan,
        source: URL,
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
        for entry in plan.regularFiles {
            guard throttle.wait(jobID: jobID, bytes: 0, isTaskCancelled: isTaskCancelled) else {
                throw CancellationError()
            }
            try verifyRegularFile(
                source: entry.source,
                staged: entry.staged,
                jobID: jobID,
                throttle: throttle,
                isTaskCancelled: isTaskCancelled,
                tracker: tracker
            )
        }
        if let expectedSourceVersion, try LocalFiles.version(at: source) != expectedSourceVersion {
            throw changed
        }
        tracker.advance(by: 0, force: true)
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
        let plan = try collectVerificationPlan(
            source: source,
            staged: staged,
            jobID: jobID,
            throttle: throttle,
            isTaskCancelled: isTaskCancelled
        )
        try verifyPlannedContent(
            plan,
            source: source,
            expectedSourceVersion: expectedSourceVersion,
            jobID: jobID,
            throttle: throttle,
            isTaskCancelled: isTaskCancelled,
            onProgress: onProgress
        )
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

                let srcCount = try POSIXIO.readFull(fd: srcFD, buffer: &tracker.srcBuf, count: toRead, isCancelled: isTaskCancelled)
                let dstCount = try POSIXIO.readFull(fd: dstFD, buffer: &tracker.dstBuf, count: toRead, isCancelled: isTaskCancelled)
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
        if try POSIXIO.readFull(fd: srcFD, buffer: &trailing, count: 1, isCancelled: isTaskCancelled) != 0 ||
            POSIXIO.readFull(fd: dstFD, buffer: &trailing, count: 1, isCancelled: isTaskCancelled) != 0 {
            throw verificationFailed
        }
    }

    /// Lightweight structural check before removing the source of a cross-volume move:
    /// verifies entry kinds, directory child sets, regular file byte sizes, and symlink
    /// targets without re-reading file contents for full SHA-256 digests.
    static func verifyTransferStructure(_ from: URL, _ to: URL) throws {
        try BlockingIO.checkCancellation()
        let lhs = try LocalFiles.metadata(from)
        let rhs = try LocalFiles.metadata(to)
        guard lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT else { throw changed }
        let files = FileManager.default
        switch lhs.st_mode & S_IFMT {
        case S_IFDIR:
            let names = try LocalFiles.names(in: from)
            guard try Set(names) == Set(LocalFiles.names(in: to)) else { throw changed }
            for name in names {
                try verifyTransferStructure(from.appending(path: name), to.appending(path: name))
            }
        case S_IFREG:
            guard lhs.st_size == rhs.st_size else { throw changed }
        case S_IFLNK:
            guard try files.destinationOfSymbolicLink(atPath: from.path) ==
                files.destinationOfSymbolicLink(atPath: to.path) else { throw changed }
        default:
            throw DirectoryFailure(.unsupported)
        }
    }
}
