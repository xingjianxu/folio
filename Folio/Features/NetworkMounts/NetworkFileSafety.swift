import AppKit
import Darwin

enum NetworkFileSafety {
    @TaskLocal static var replacement: SavedVersion?

    @MainActor static func confirm(_ file: URL) async throws {
        let alert = NSAlert()
        alert.messageText = "在网络卷上替换“\(file.lastPathComponent)”？"
        alert.informativeText = "服务器可能无法原子替换文件。Folio 会先在本机备份旧文件。断网或其他人同时修改时，可能需要从备份恢复。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "备份并替换")
        let response = try await AsyncAlertPresenter.present(alert)
        guard response == .alertSecondButtonReturn else {
            throw ActionFailure.rejected("已取消网络文件替换。")
        }
    }

    static func publish(_ work: URL, to file: URL, expected: String?, volume: NetworkVolumes.Entry) async throws {
        let copy = replacement
        guard volume.volume.contains(work.path), file.path != volume.volume.path else { throw MountFailure.offline }
        if let ftp = volume.ftp { try await ftp.verify(work) }
        try Task.checkCancellation()

        let prep = try await BlockingIO.run(queue: .transfer) { () -> (incoming: stat, digest: Data?) in
            let incoming = try LocalFiles.metadata(work)
            let digest = incoming.st_mode & S_IFMT == S_IFREG ? try FileTransfer.digest(work) : nil
            if expected != nil {
                guard let copy, copy.file == file, digest != nil,
                      try FileTransfer.digest(copy.contents) == copy.digest,
                      try FileTransfer.digest(file) == copy.digest else { throw FileTransfer.changed }
            }
            return (incoming, digest)
        }

        if expected != nil {
            if let ftp = volume.ftp { try await ftp.verify(file) }
        }

        let copied = try await BlockingIO.run(queue: .transfer) { () -> Bool in
            try BlockingIO.checkCancellation()
            if let expected {
                guard try NetworkVolumes.check(file, writing: true) == volume,
                      try LocalFiles.version(at: file) == expected else { throw FileTransfer.changed }
                // FUSE backends can ignore RENAME_SWAP. Never unlink the original to make space.
                guard rename(work.path, file.path) == 0 else { throw LocalFiles.error() }
                return false
            } else {
                guard try NetworkVolumes.check(file, writing: true) == volume else { throw MountFailure.offline }
                var existing = stat()
                guard lstat(file.path, &existing) != 0, errno == ENOENT else { throw FileTransfer.changed }
                if renamex_np(work.path, file.path, UInt32(RENAME_EXCL)) != 0 {
                    guard [ENOTSUP, EINVAL, ENOSYS].contains(errno), prep.digest != nil else { throw LocalFiles.error() }
                    try exclusiveCopy(work, to: file, permissions: prep.incoming.st_mode & 0o777)
                    return true
                }
                return false
            }
        }

        try await BlockingIO.run(queue: .transfer) {
            guard try NetworkVolumes.check(file) == volume else { throw MountFailure.offline }
        }
        if let ftp = volume.ftp { try await ftp.verify(file) }
        try await BlockingIO.run(queue: .transfer) {
            if let digest = prep.digest, try FileTransfer.digest(file) != digest { throw FileTransfer.changed }
            if copied {
                let path = LocalFiles.path(of: work)
                guard try NetworkVolumes.check(work, writing: true) == volume,
                      try DeleteStamp(LocalFiles.metadata(work), path: path) == DeleteStamp(prep.incoming, path: path),
                      try FileTransfer.digest(work) == prep.digest else { throw FileTransfer.changed }
                guard unlink(work.path) == 0 else { throw LocalFiles.error() }
            }
        }
        if copied, let ftp = volume.ftp { try await ftp.verify(work, removed: true) }
    }

    /// Synchronous helper for local/non-FTP callers (FTP requires async `publish`).
    static func publishBlocking(_ work: URL, to file: URL, expected: String?, volume: NetworkVolumes.Entry) throws {
        guard volume.ftp == nil else { throw MountFailure.pending }
        guard volume.volume.contains(work.path), file.path != volume.volume.path else { throw MountFailure.offline }
        try BlockingIO.checkCancellation()
        let incoming = try LocalFiles.metadata(work)
        let digest = incoming.st_mode & S_IFMT == S_IFREG ? try FileTransfer.digest(work) : nil
        var copied = false
        if let expected {
            guard let copy = replacement, copy.file == file, digest != nil,
                  try FileTransfer.digest(copy.contents) == copy.digest,
                  try FileTransfer.digest(file) == copy.digest else { throw FileTransfer.changed }
            guard try NetworkVolumes.check(file, writing: true) == volume,
                  try LocalFiles.version(at: file) == expected else { throw FileTransfer.changed }
            guard rename(work.path, file.path) == 0 else { throw LocalFiles.error() }
        } else {
            guard try NetworkVolumes.check(file, writing: true) == volume else { throw MountFailure.offline }
            var existing = stat()
            guard lstat(file.path, &existing) != 0, errno == ENOENT else { throw FileTransfer.changed }
            if renamex_np(work.path, file.path, UInt32(RENAME_EXCL)) != 0 {
                guard [ENOTSUP, EINVAL, ENOSYS].contains(errno), digest != nil else { throw LocalFiles.error() }
                try exclusiveCopy(work, to: file, permissions: incoming.st_mode & 0o777)
                copied = true
            }
        }
        guard try NetworkVolumes.check(file) == volume else { throw MountFailure.offline }
        if let digest, try FileTransfer.digest(file) != digest { throw FileTransfer.changed }
        if copied {
            let path = LocalFiles.path(of: work)
            guard try NetworkVolumes.check(work, writing: true) == volume,
                  try DeleteStamp(LocalFiles.metadata(work), path: path) == DeleteStamp(incoming, path: path),
                  try FileTransfer.digest(work) == digest else { throw FileTransfer.changed }
            guard unlink(work.path) == 0 else { throw LocalFiles.error() }
        }
    }

    /// Some mounts do not implement RENAME_EXCL. Never downgrade to an unchecked rename.
    /// Keep the source until the new object has been closed and independently verified.
    static func exclusiveCopy(_ work: URL, to file: URL, permissions: mode_t) throws {
        let source = open(work.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard source >= 0 else { throw LocalFiles.error() }
        defer { close(source) }
        let target = open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, permissions)
        guard target >= 0 else { throw LocalFiles.error() }
        var closed = false
        defer { if !closed { close(target) } }
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            try BlockingIO.checkCancellation()
            let readCount = buffer.withUnsafeMutableBytes { ptr -> Int in
                while true {
                    let n = Darwin.read(source, ptr.baseAddress!, ptr.count)
                    if n < 0 && errno == EINTR { continue }
                    return n
                }
            }
            if readCount == 0 { break }
            guard readCount > 0 else { throw LocalFiles.error() }
            try buffer.withUnsafeBytes { raw in
                try POSIXIO.writeAll(fd: target, buffer: UnsafeRawBufferPointer(start: raw.baseAddress, count: readCount))
            }
        }
        guard fsync(target) == 0 else { throw LocalFiles.error() }
        guard close(target) == 0 else {
            closed = true
            throw LocalFiles.error()
        }
        closed = true
    }
}
