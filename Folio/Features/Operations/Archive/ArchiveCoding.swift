import Darwin
import Foundation

private func cancelled() -> Bool { BlockingIO.isCancelled }

/// An unlinked, seekable intermediate for the TAR inside gzip, bzip2, xz or zstd.
func archiveScratch() throws -> FileHandle {
    let url = URL.temporaryDirectory.appending(path: "folio-tar-" + UUID().uuidString)
    let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw LocalFiles.error() }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard unlink(url.path) == 0 else { throw LocalFiles.error() }
    return file
}

private final class ArchiveSink {
    var error: Error?
    var remaining: UInt64
    let write: (UnsafeRawBufferPointer) throws -> Void

    init(limit: UInt64, write: @escaping (UnsafeRawBufferPointer) throws -> Void) {
        remaining = limit
        self.write = write
    }

    static func extract(_ handle: OpaquePointer, index: UInt32, limit: UInt64,
                        into write: (UnsafeRawBufferPointer) throws -> Void) throws -> UInt64 {
        try withoutActuallyEscaping(write) { callback in
            let sink = ArchiveSink(limit: limit, write: callback)
            let ok = fa_extract(handle, index, { context, data, count in
                guard let context, let data else { return false }
                let sink = Unmanaged<ArchiveSink>.fromOpaque(context).takeUnretainedValue()
                guard UInt64(count) <= sink.remaining else { return false }
                do {
                    try BlockingIO.checkCancellation()
                    try sink.write(UnsafeRawBufferPointer(start: data, count: Int(count)))
                    sink.remaining -= UInt64(count)
                    return true
                } catch {
                    sink.error = error
                    return false
                }
            }, Unmanaged.passUnretained(sink).toOpaque())
            try BlockingIO.checkCancellation()
            if let error = sink.error { throw error }
            guard ok else { throw ArchiveReader.invalid }
            return limit - sink.remaining
        }
    }
}

final class ArchiveReader {
    static let invalid = ActionFailure.rejected("无法验证压缩包，请检查格式、密码和文件完整性。")
    struct PasswordRequired: LocalizedError {
        var errorDescription: String? { "文件名已加密，请输入正确的压缩包密码。" }
    }

    struct Entry {
        let index: UInt32
        let path: String
        let directory: Bool
        let readable: Bool
        let locked: Bool
        let size: UInt64
        let packed: UInt64?
        let block: UInt32?
        let modifiedUnixMillis: Int64?
    }

    private let file: FileHandle
    let handle: OpaquePointer
    let format: String
    let headerEncrypted: Bool
    let encoding: ArchiveEncoding
    let encodingChoice: ArchiveEncoding
    private var index: UInt32 = 0
    private var compressedTar = false
    private var hidesPackedSize: Bool { compressedTar || format == "ISO" || format == "UDF" }

    private static func isUSTAR(_ fd: Int32, fileSize: UInt64) -> Bool {
        guard fileSize >= 262 else { return false }
        var magic = [UInt8](repeating: 0, count: 5)
        return pread(fd, &magic, 5, 257) == 5 && magic == [0x75, 0x73, 0x74, 0x61, 0x72]
    }

    /// Scans the ECMA-119 / ECMA-167 Volume Recognition Sequence starting at 0x8000.
    private static func detectDiscImage(_ fd: Int32, fileSize: UInt64) -> (iso: Bool, udf: Bool) {
        let start: UInt64 = 0x8000
        let sector: UInt64 = 2048
        guard fileSize >= start + sector, !isUSTAR(fd, fileSize: fileSize) else { return (false, false) }
        let cd001: [UInt8] = [0x43, 0x44, 0x30, 0x30, 0x31]
        let bea01: [UInt8] = [0x42, 0x45, 0x41, 0x30, 0x31]
        let nsr02: [UInt8] = [0x4E, 0x53, 0x52, 0x30, 0x32]
        let nsr03: [UInt8] = [0x4E, 0x53, 0x52, 0x30, 0x33]
        let tea01: [UInt8] = [0x54, 0x45, 0x41, 0x30, 0x31]
        let boot2: [UInt8] = [0x42, 0x4F, 0x4F, 0x54, 0x32]
        var hasISO = false
        var hasUDF = false
        var zeroRun = 0
        var header = [UInt8](repeating: 0, count: 7)
        for step in 0..<32 {
            let offset = start + UInt64(step) * sector
            guard offset + 7 <= fileSize, pread(fd, &header, 7, off_t(offset)) == 7 else { break }
            let identifier = Array(header[1..<6])
            if identifier == cd001 && (header[6] == 1 || header[6] == 2) {
                hasISO = true
                zeroRun = 0
            } else if header[0] == 0 && header[6] == 1 && (identifier == bea01 || identifier == nsr02 || identifier == nsr03) {
                hasUDF = true
                zeroRun = 0
            } else if header[0] == 0 && header[6] == 1 && (identifier == tea01 || identifier == boot2) {
                zeroRun = 0
            } else if (hasISO || hasUDF) && header.allSatisfy({ $0 == 0 }) && zeroRun < 2 {
                zeroRun += 1
            } else {
                break
            }
            if hasISO && hasUDF { break }
        }
        return (hasISO, hasUDF)
    }

    init(_ url: URL, password: String = "", encoding choice: ArchiveEncoding = .automatic,
         scratchLimit: UInt64 = .max) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Self.invalid }
        var input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        var signature = [UInt8](repeating: 0, count: 8)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              pread(fd, &signature, 8, 0) == 8 else { throw Self.invalid }
        let candidates: [(id: UInt8, name: String)]
        if signature.starts(with: [0x50, 0x4b, 3, 4]) || signature.starts(with: [0x50, 0x4b, 5, 6]) ||
            signature.starts(with: [0x50, 0x4b, 7, 8]) { candidates = [(1, "ZIP")] }
        else if signature.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { candidates = [(7, "7z")] }
        else if signature.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07]) {
            let rarID: UInt8 = signature[6] == 1 ? 0xcc : 3
            candidates = [(rarID, rarID == 3 ? "RAR" : "RAR5")]
        } else {
            let filter: UInt8?
            if signature.starts(with: [0x1f, 0x8b]) { filter = 0xef }
            else if signature.starts(with: [0x42, 0x5a, 0x68]) { filter = 2 }
            else if signature.starts(with: [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0]) { filter = 0x0c }
            else if signature.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) { filter = 0x0e }
            else { filter = nil }
            if let filter {
                compressedTar = true
                let temp = try archiveScratch()
                try Self.unwrap(input, filter: filter, into: temp, limit: scratchLimit)
                input = temp
                candidates = [(0xee, "TAR")]
            } else {
                let disc = Self.detectDiscImage(fd, fileSize: UInt64(max(0, info.st_size)))
                if disc.udf && disc.iso {
                    // Hybrid discs often store only a README stub in ISO 9660; prefer UDF and fall back to ISO.
                    candidates = [(0xe0, "UDF"), (0xe7, "ISO")]
                } else if disc.udf {
                    candidates = [(0xe0, "UDF")]
                } else if disc.iso {
                    candidates = [(0xe7, "ISO")]
                } else {
                    candidates = [(0xee, "TAR")]
                }
            }
        }

        file = input
        var opened: (handle: OpaquePointer, id: UInt8, name: String, protected: Bool)?
        var requestedPassword = false
        for candidate in candidates {
            var protected = false
            guard let archive = fa_open(input.fileDescriptor, candidate.id, password, cancelled, &protected) else {
                try BlockingIO.checkCancellation()
                if protected { requestedPassword = true }
                continue
            }
            if candidate.id == 0xe0, candidates.count > 1, fa_count(archive) == 0 {
                var fallbackProtected = false
                if let fallback = fa_open(input.fileDescriptor, 0xe7, password, cancelled, &fallbackProtected) {
                    if fa_count(fallback) > 0 {
                        fa_close(archive)
                        opened = (fallback, 0xe7, "ISO", fallbackProtected)
                        break
                    }
                    fa_close(fallback)
                } else if BlockingIO.isCancelled {
                    fa_close(archive)
                    throw CancellationError()
                }
            }
            opened = (archive, candidate.id, candidate.name, protected)
            break
        }
        guard let opened else {
            try BlockingIO.checkCancellation()
            if requestedPassword { throw PasswordRequired() }
            throw Self.invalid
        }
        handle = opened.handle
        format = opened.name
        headerEncrypted = opened.protected
        encodingChoice = choice
        let automatic = choice == .automatic
        do {
            encoding = try automatic && opened.id == 1 ? Self.detect(opened.handle) : (automatic ? .utf8 : choice)
        } catch { fa_close(opened.handle); throw error }
    }

    deinit { fa_close(handle) }

    private static func unwrap(_ input: FileHandle, filter: UInt8, into output: FileHandle, limit: UInt64) throws {
        var protected = false
        guard let stream = fa_open(input.fileDescriptor, filter, "", cancelled, &protected) else { throw invalid }
        defer { fa_close(stream) }
        guard fa_count(stream) == 1 else { throw invalid }
        var space = statfs()
        guard fstatfs(output.fileDescriptor, &space) == 0 else { throw invalid }
        let free = UInt64(space.f_bavail) * UInt64(space.f_bsize)
        _ = try ArchiveSink.extract(stream, index: 0, limit: min(limit, free - min(free, 512 << 20))) { buffer in
            try POSIXIO.writeAll(fd: output.fileDescriptor, buffer: buffer)
        }
    }

    private static func detect(_ archive: OpaquePointer) throws -> ArchiveEncoding {
        var sample = Data()
        for index in 0..<fa_count(archive) {
            try BlockingIO.checkCancellation()
            var item = FAItem()
            guard fa_item(archive, index, &item), let name = item.name else { throw invalid }
            guard item.legacy else { continue }
            let data = Data(bytes: name, count: Int(item.length))
            if String(data: data, encoding: .utf8) != nil { continue }
            sample.append(data)
            sample.append(10)
            if sample.count >= 64 * 1024 { break }
        }
        return ArchiveEncoding.detect(sample)
    }

    func next() throws -> Entry? {
        while index < fa_count(handle) {
            try BlockingIO.checkCancellation()
            let current = index
            index += 1
            var item = FAItem()
            guard fa_item(handle, current, &item), let name = item.name, item.length <= 1 << 20,
                  !(item.unsafeType && item.directory), item.size <= Int64.max else { throw Self.invalid }
            let bytes = Data(bytes: name, count: Int(item.length))
            let utf8 = String(data: bytes, encoding: .utf8)
            let decoded = item.legacy && !(encodingChoice == .automatic && utf8 != nil) ? String(data: bytes, encoding: encoding.encoding) : utf8
            guard var path = decoded else { throw ActionFailure.rejected("文件名无法按所选编码读取，请更换编码。") }
            while path.hasPrefix("./") { path.removeFirst(2) }
            if item.directory && (path.isEmpty || path == ".") { continue }
            if item.directory && path.hasSuffix("/") { path.removeLast() }
            guard !path.contains("\\"), FileScheduler.validPath(path), path.split(separator: "/").count <= 128,
                  !(path.utf8.dropFirst().first == 58 && path.first?.isASCII == true && path.first?.isLetter == true) else { throw Self.invalid }
            return Entry(index: current, path: path, directory: item.directory, readable: !item.directory && !item.unsafeType,
                         locked: item.encrypted, size: item.size,
                         packed: hidesPackedSize || item.packed == .max ? nil : item.packed,
                         block: item.block == .max ? nil : item.block,
                         modifiedUnixMillis: item.modifiedUnixMillis == .min ? nil : item.modifiedUnixMillis)
        }
        return nil
    }

    func stream(_ entry: Entry, into output: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard entry.readable, try ArchiveSink.extract(handle, index: entry.index, limit: entry.size, into: output) == entry.size
        else { throw Self.invalid }
    }

    func read(_ path: String, limit: UInt64) throws -> Data {
        while let entry = try next() {
            if entry.path != path { continue }
            guard entry.size <= limit else { throw ActionFailure.rejected("压缩包成员超过预览大小限制。") }
            var data = Data()
            data.reserveCapacity(Int(entry.size))
            try stream(entry) { buffer in
                if let base = buffer.baseAddress, buffer.count > 0 {
                    data.append(base.assumingMemoryBound(to: UInt8.self), count: buffer.count)
                }
            }
            return data
        }
        throw Self.invalid
    }
}

/// ZIP files may omit directory headers. Every prefix of a member is
/// still a directory, regardless of whether its header comes first or last.
struct ArchiveLayout {
    private(set) var members: [String: Bool] = [:]
    private(set) var folders: Set<String> = [""]
    private var bytes = 0

    mutating func insert(_ path: String, folder: Bool) throws {
        let conflict = ActionFailure.rejected("压缩包内的路径无效或已有同名项目。")
        guard FileScheduler.validPath(path), !path.contains("\\"),
              path.split(separator: "/").count <= 128,
              members[path] == nil, folder || !folders.contains(path) else { throw conflict }
        bytes += path.utf8.count
        guard members.count < 250_000, bytes <= 32 << 20 else { throw ArchiveReader.invalid }
        members[path] = folder
        if folder { folders.insert(path) }
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty && folders.insert(parent).inserted {
            guard members[parent] != false else { throw conflict }
            parent = (parent as NSString).deletingLastPathComponent
        }
        guard folders.count <= 250_000 else { throw ArchiveReader.invalid }
    }
}
