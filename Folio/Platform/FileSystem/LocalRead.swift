#if os(macOS)
import Darwin
import Foundation
import ImageIO
import os

extension FolioContext {
    func withLocalRead<T: Sendable>(
        for id: FolioResourceID,
        _ operation: @MainActor (LocalRead) async throws -> T
    ) async throws -> T {
        guard id.source == source else { throw DirectoryFailure(.accessDenied) }
        let read = try await LocalRead.open(id: id)
        let key = ObjectIdentifier(read)
        localReads[key] = read
        defer {
            localReads[key] = nil
            read.close()
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result = try await operation(read)
            try Task.checkCancellation()
            return result
        } onCancel: { read.close() }
    }
}

final class LocalRead: Sendable {
    let size: UInt64
    let version: String
    private let modified: timespec
    private struct Descriptor {
        let fd: Int32
        var readers = 0
        var closed = false
    }

    private let descriptor: OSAllocatedUnfairLock<Descriptor>

    @concurrent
    static func open(id: FolioResourceID) async throws -> LocalRead {
        try Task.checkCancellation()
        return try open(url: LocalFiles.url(for: id), id: id)
    }

    static func open(url: URL, id: FolioResourceID?) throws -> LocalRead {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw LocalFiles.error() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0,
              id == nil || LocalFiles.identity(info, path: LocalFiles.path(of: url)) == id?.objectID else {
            Darwin.close(fd)
            throw DirectoryFailure(.stale)
        }
        return LocalRead(fd, info: info)
    }

    private init(_ fd: Int32, info: stat) {
        size = UInt64(info.st_size)
        version = LocalFiles.version(info)
        modified = info.st_mtimespec
        descriptor = OSAllocatedUnfairLock(initialState: Descriptor(fd: fd))
    }

    deinit { close() }

    func close() {
        descriptor.withLock { state in
            guard !state.closed else { return }
            state.closed = true
            if state.readers == 0 { Darwin.close(state.fd) }
        }
    }

    private func acquireDescriptor() -> Int32? {
        descriptor.withLock { state in
            guard !state.closed else { return nil }
            state.readers += 1
            return state.fd
        }
    }

    private func releaseDescriptor() {
        descriptor.withLock { state in
            state.readers -= 1
            if state.closed, state.readers == 0 { Darwin.close(state.fd) }
        }
    }

    private func verify(_ fd: Int32, requireSameVersion: Bool) throws {
        var info = stat()
        // An open media descriptor follows the inode through renames.
        // Static previews can additionally reject a change in ctime.
        guard fstat(fd, &info) == 0, info.st_nlink > 0, info.st_size == size,
              info.st_mtimespec.tv_sec == modified.tv_sec, info.st_mtimespec.tv_nsec == modified.tv_nsec,
              !requireSameVersion || LocalFiles.version(info) == version else {
            close()
            throw POSIXError(.ESTALE)
        }
    }

    func imageSource() -> CGImageSource? {
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info else { return 0 }
                return Unmanaged<LocalRead>.fromOpaque(info).takeUnretainedValue()
                    .copyBytes(to: buffer, position: position, count: count)
            }, releaseInfo: { info in
                if let info { Unmanaged<LocalRead>.fromOpaque(info).release() }
            })
        let retained = Unmanaged.passRetained(self)
        guard let provider = CGDataProvider(directInfo: retained.toOpaque(), size: off_t(size),
                                            callbacks: &callbacks) else {
            retained.release()
            return nil
        }
        return CGImageSourceCreateWithDataProvider(provider, nil)
    }

    /// ImageIO seeks within the authorized descriptor without copying the whole file.
    private func copyBytes(to buffer: UnsafeMutableRawPointer, position: off_t, count: Int) -> Int {
        guard position >= 0, position <= size, count > 0 else { return 0 }
        guard let fd = acquireDescriptor() else { return 0 }
        defer { releaseDescriptor() }
        var countRead = 0
        let length = Int(min(UInt64(count), size - UInt64(position)))
        while countRead < length {
            let size = pread(fd, buffer.advanced(by: countRead), length - countRead, position + off_t(countRead))
            if size < 0, errno == EINTR { continue }
            guard size > 0 else { break }
            countRead += size
        }
        return countRead
    }

    /// Never expose the descriptor or an unscoped mapping. An in-flight read
    /// holds its own reference, so cancellation cannot recycle its FD mid-read.
    @concurrent
    func read(offset: UInt64, count: Int, requireSameVersion: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw POSIXError(.EINVAL) }
        guard let fd = acquireDescriptor() else { throw POSIXError(.EBADF) }
        defer { releaseDescriptor() }
        try verify(fd, requireSameVersion: requireSameVersion)
        guard count > 0 else { return Data() }

        // Read directly into the returned Data and reuse that buffer for each syscall.
        var result = Data(count: count)
        try result.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            var done = 0
            while done < count {
                try Task.checkCancellation()
                let n = pread(
                    fd, buffer.baseAddress!.advanced(by: done),
                    min(count - done, 1 << 20), off_t(offset) + off_t(done)
                )
                if n < 0, errno == EINTR { continue }
                if n == 0 {
                    close()
                    throw POSIXError(.ESTALE)
                }
                guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                done += n
            }
        }
        try Task.checkCancellation()
        // Check again to detect changes that occur during the read.
        try verify(fd, requireSameVersion: requireSameVersion)
        guard descriptor.withLock({ !$0.closed }) else { throw POSIXError(.EBADF) }
        return result
    }
}

#endif
