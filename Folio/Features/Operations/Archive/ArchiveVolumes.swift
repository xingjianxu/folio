import Foundation

extension LocalArchives {
    /// Read the central directory for display only. libarchive validates
    /// contents and makes all decoding decisions (including ZIP64).
    static func packedSizes(_ url: URL) -> [String: UInt64] {
        guard let input = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? input.close() }
        func integer<T: FixedWidthInteger>(_ data: Data, _ index: Int, _: T.Type) -> UInt64 {
            data.withUnsafeBytes { UInt64(T(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: T.self))) }
        }
        do {
            let size = try input.seekToEnd()
            try input.seek(toOffset: size - min(size, 65_557))
            guard let tail = try input.readToEnd(), let end = tail.range(of: Data([80, 75, 5, 6]), options: .backwards)?.lowerBound,
                  tail.count >= end + 22 else { return [:] }
            let count = integer(tail, end + 10, UInt16.self)
            let start = integer(tail, end + 16, UInt32.self)
            guard start < size, count < 65_535 else { return [:] }
            try input.seek(toOffset: start)
            var sizes: [String: UInt64] = [:]
            for _ in 0..<count {
                guard let header = try input.read(upToCount: 46), header.count == 46,
                      header.starts(with: [80, 75, 1, 2]) else { break }
                let name = integer(header, 28, UInt16.self)
                let extra = integer(header, 30, UInt16.self) + integer(header, 32, UInt16.self)
                guard let bytes = try input.read(upToCount: Int(name)), bytes.count == name else { break }
                let packed = integer(header, 20, UInt32.self)
                if packed < UInt32.max { sizes[String(decoding: bytes, as: UTF8.self)] = packed }
                try input.seek(toOffset: input.offset() + extra)
            }
            return sizes
        } catch { return [:] }
    }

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
