import Foundation

extension LocalArchives {
    static func split(_ archive: URL, into directory: URL, volumeBytes: UInt64) throws {
        let temp = FileTransfer.staging(at: directory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let stage = try FileTransfer.StagingEntry(temp)
        defer { stage.cleanUp() }
        let reader = try FileHandle(forReadingFrom: archive)
        defer { try? reader.close() }
        var remaining = UInt64(try LocalFiles.metadata(archive).st_size)
        var part = 1
        while remaining > 0 {
            guard part < 100_000 else { throw ArchiveReader.invalid }
            let name = directory.deletingPathExtension().lastPathComponent + String(format: ".%03d", part)
            let url = temp.appending(path: name)
            let descriptor = open(url.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw LocalFiles.error() }
            let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? output.close() }
            var left = min(volumeBytes, remaining)
            while left > 0 {
                try Task.checkCancellation()
                guard let bytes = try reader.read(upToCount: Int(min(1 << 20, left))), !bytes.isEmpty else {
                    throw ArchiveReader.invalid
                }
                try output.write(contentsOf: bytes)
                left -= UInt64(bytes.count)
                remaining -= UInt64(bytes.count)
            }
            try output.synchronize()
            part += 1
        }
        try FileTransfer.publish(temp, to: directory)
    }

    static func join(_ first: URL, id: String) throws -> Catalog {
        let base = first.deletingPathExtension()
        let parent = first.deletingLastPathComponent()
        let names = try FileManager.default.contentsOfDirectory(atPath: parent.path)
        let numbers = names.compactMap { name -> Int? in
            let stem = base.lastPathComponent + "."
            guard name.hasPrefix(stem), let part = Int(name.dropFirst(stem.count)),
                  part > 0, part < 100_000, name == stem + String(format: "%03d", part) else { return nil }
            return part
        }
        guard let last = numbers.max() else { throw ArchiveReader.invalid }
        let temp = URL.temporaryDirectory.appending(path: "folio-parts-\(UUID().uuidString)")
        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LocalFiles.error() }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var success = false
        defer {
            try? output.close()
            if !success { unlink(temp.path) }
        }
        var inputs: [URL: String] = [:]
        for part in 1...last {
            let suffix = String(format: "%03d", part)
            let url = base.appendingPathExtension(suffix)
            guard let info = try? LocalFiles.metadata(url), info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0 else { throw ActionFailure.rejected("请检查分卷 ." + suffix) }
            inputs[url] = LocalFiles.version(info)
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw LocalFiles.error() }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            while let bytes = try input.read(upToCount: 1 << 20), !bytes.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: bytes)
            }
        }
        success = true
        return Catalog(id: id, url: temp, original: inputs, depth: 0, used: 0, temporary: temp)
    }
}
