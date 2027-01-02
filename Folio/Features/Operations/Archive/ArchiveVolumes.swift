import Darwin
import Foundation

extension LocalArchives {
    static func stageSplit(_ archive: URL, into directory: URL, volumeBytes: UInt64) throws
        -> (temp: URL, stage: FileTransfer.StagingEntry) {
        let temp = FileTransfer.staging(at: directory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let stage = try FileTransfer.StagingEntry(temp)
        var handoff = false
        defer { if !handoff { stage.cleanUp() } }
        let inputFD = open(archive.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard inputFD >= 0 else { throw LocalFiles.error() }
        defer { close(inputFD) }
        var remaining = UInt64(max(0, try LocalFiles.metadata(archive).st_size))
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var part = 1
        while remaining > 0 {
            guard part < 100_000 else { throw ArchiveReader.invalid }
            let name = directory.deletingPathExtension().lastPathComponent + String(format: ".%03d", part)
            let url = temp.appending(path: name)
            let outputFD = open(url.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_EXCL | O_CLOEXEC, 0o600)
            guard outputFD >= 0 else { throw LocalFiles.error() }
            var closed = false
            defer { if !closed { close(outputFD) } }
            var left = min(volumeBytes, remaining)
            while left > 0 {
                try BlockingIO.checkCancellation()
                let wanted = Int(min(UInt64(buffer.count), left))
                let readCount = try POSIXIO.readFull(fd: inputFD, buffer: &buffer, count: wanted)
                guard readCount > 0 else { throw ArchiveReader.invalid }
                try buffer.withUnsafeBytes { raw in
                    try POSIXIO.writeAll(fd: outputFD, buffer: UnsafeRawBufferPointer(start: raw.baseAddress, count: readCount))
                }
                left -= UInt64(readCount)
                remaining -= UInt64(readCount)
            }
            guard close(outputFD) == 0 else {
                closed = true
                throw LocalFiles.error()
            }
            closed = true
            part += 1
        }
        handoff = true
        return (temp, stage)
    }

    static func joinParts(_ first: URL) throws -> (temp: URL, inputs: [URL: String]) {
        let base = first.deletingPathExtension()
        let parent = first.deletingLastPathComponent()
        let names = try LocalFiles.names(in: parent)
        let numbers = names.compactMap { name -> Int? in
            let stem = base.lastPathComponent + "."
            guard name.hasPrefix(stem), let part = Int(name.dropFirst(stem.count)),
                  part > 0, part < 100_000, name == stem + String(format: "%03d", part) else { return nil }
            return part
        }
        guard let last = numbers.max() else { throw ArchiveReader.invalid }
        let temp = URL.temporaryDirectory.appending(path: "folio-parts-\(UUID().uuidString)")
        let outputFD = open(temp.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_EXCL | O_CLOEXEC, 0o600)
        guard outputFD >= 0 else { throw LocalFiles.error() }
        var closed = false
        var success = false
        defer {
            if !closed { close(outputFD) }
            if !success { unlink(temp.path) }
        }
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var inputs: [URL: String] = [:]
        for part in 1...last {
            try BlockingIO.checkCancellation()
            let suffix = String(format: "%03d", part)
            let url = base.appendingPathExtension(suffix)
            guard let info = try? LocalFiles.metadata(url), info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0 else { throw ActionFailure.rejected("请检查分卷 ." + suffix) }
            inputs[url] = LocalFiles.version(info)
            let inputFD = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard inputFD >= 0 else { throw LocalFiles.error() }
            defer { close(inputFD) }
            while true {
                try BlockingIO.checkCancellation()
                let readCount = buffer.withUnsafeMutableBytes { ptr -> Int in
                    while true {
                        let n = Darwin.read(inputFD, ptr.baseAddress!, ptr.count)
                        if n < 0 && errno == EINTR { continue }
                        return n
                    }
                }
                if readCount == 0 { break }
                guard readCount > 0 else { throw LocalFiles.error() }
                try buffer.withUnsafeBytes { raw in
                    try POSIXIO.writeAll(fd: outputFD, buffer: UnsafeRawBufferPointer(start: raw.baseAddress, count: readCount))
                }
            }
        }
        guard close(outputFD) == 0 else {
            closed = true
            throw LocalFiles.error()
        }
        closed = true
        success = true
        return (temp, inputs)
    }
}
