#if os(macOS)
import Darwin
import Foundation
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
    private let modified: timespec?
    private let descriptor: OSAllocatedUnfairLock<Int32>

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
        return LocalRead(fd, info: info, cachedThumbnail: id == nil)
    }

    private init(_ fd: Int32, info: stat, cachedThumbnail: Bool) {
        size = UInt64(info.st_size)
        // The cache atomically replaces whole files and touches mtime on
        // every hit for LRU. Concurrent observers can share the same inode.
        modified = cachedThumbnail ? nil : info.st_mtimespec
        descriptor = OSAllocatedUnfairLock(initialState: fd)
    }

    deinit { close() }

    func close() {
        descriptor.withLock { fd in
            guard fd >= 0 else { return }
            Darwin.close(fd)
            fd = -1
        }
    }

    private func verify(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_nlink > 0, info.st_size == size,
              modified.map({ info.st_mtimespec.tv_sec == $0.tv_sec &&
                  info.st_mtimespec.tv_nsec == $0.tv_nsec }) ?? true else {
            close()
            throw POSIXError(.ESTALE)
        }
        return info
    }

    /// Never expose the descriptor or an unscoped mapping. An in-flight read
    /// holds its own reference, so cancellation cannot recycle its FD mid-read.
    @concurrent
    func read(offset: UInt64, count: Int) async throws -> Data {
        try Task.checkCancellation()
        guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw POSIXError(.EINVAL) }
        let fd = try descriptor.withLock { original -> Int32 in
            guard original >= 0 else { throw POSIXError(.EBADF) }
            let copy = fcntl(original, F_DUPFD_CLOEXEC, 0)
            guard copy >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return copy
        }
        defer { Darwin.close(fd) }
        let info = try verify(fd)
        guard count > 0 else { return Data() }
        let result: Data
        // A concurrent truncate can fault a mapping. Only map immutable
        // files, in page-aligned windows, and copy before releasing the map.
        let delta = Int(offset % UInt64(getpagesize()))
        if info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0,
           count >= 65536, count <= Int.max - delta,
           let map = mmap(nil, count + delta, PROT_READ, MAP_PRIVATE, fd, off_t(offset) - off_t(delta)),
           map != MAP_FAILED {
            defer { munmap(map, count + delta) }
            result = Data(bytes: map.advanced(by: delta), count: count)
        } else {
            var bytes = Data(count: count)
            try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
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
            result = bytes
        }
        try Task.checkCancellation()
        _ = try verify(fd)
        guard descriptor.withLock({ $0 >= 0 }) else { throw POSIXError(.EBADF) }
        return result
    }
}

#endif
