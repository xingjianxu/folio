import Darwin
import Foundation

private func cancelled() -> Bool { Task.isCancelled }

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
    let write: (Data) throws -> Void

    init(limit: UInt64, write: @escaping (Data) throws -> Void) {
        remaining = limit
        self.write = write
    }

    static func extract(_ handle: OpaquePointer, index: UInt32, limit: UInt64,
                        into write: (Data) throws -> Void) throws -> UInt64 {
        try withoutActuallyEscaping(write) { callback in
            let sink = ArchiveSink(limit: limit, write: callback)
            let ok = fa_extract(handle, index, { context, data, count in
                guard let context, let data else { return false }
                let sink = Unmanaged<ArchiveSink>.fromOpaque(context).takeUnretainedValue()
                guard UInt64(count) <= sink.remaining else { return false }
                do {
                    try Task.checkCancellation()
                    try sink.write(Data(bytes: data, count: Int(count)))
                    sink.remaining -= UInt64(count)
                    return true
                } catch { sink.error = error; return false }
            }, Unmanaged.passUnretained(sink).toOpaque())
            try Task.checkCancellation()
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

    init(_ url: URL, password: String = "", encoding choice: ArchiveEncoding = .automatic,
         scratchLimit: UInt64 = .max) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Self.invalid }
        var input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        var signature = [UInt8](repeating: 0, count: 8)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              pread(fd, &signature, 8, 0) == 8 else { throw Self.invalid }
        let id: UInt8
        if signature.starts(with: [0x50, 0x4b, 3, 4]) || signature.starts(with: [0x50, 0x4b, 5, 6]) ||
            signature.starts(with: [0x50, 0x4b, 7, 8]) { id = 1; format = "ZIP" }
        else if signature.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { id = 7; format = "7z" }
        else if signature.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07]) {
            id = signature[6] == 1 ? 0xcc : 3
            format = id == 3 ? "RAR" : "RAR5"
        } else {
            id = 0xee
            format = "TAR"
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
            }
        }

        file = input
        var protected = false
        guard let archive = fa_open(input.fileDescriptor, id, password, cancelled, &protected) else {
            try Task.checkCancellation()
            if protected { throw PasswordRequired() }
            throw Self.invalid
        }
        handle = archive
        headerEncrypted = protected
        encodingChoice = choice
        let automatic = choice == .automatic
        do {
            encoding = try automatic && id == 1 ? Self.detect(archive) : (automatic ? .utf8 : choice)
        } catch { fa_close(archive); throw error }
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
        _ = try ArchiveSink.extract(stream, index: 0, limit: min(limit, free - min(free, 512 << 20))) {
            try output.write(contentsOf: $0)
        }
    }

    private static func detect(_ archive: OpaquePointer) throws -> ArchiveEncoding {
        var sample = Data()
        for index in 0..<fa_count(archive) {
            try Task.checkCancellation()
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
            try Task.checkCancellation()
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
                         packed: compressedTar || item.packed == .max ? nil : item.packed,
                         block: item.block == .max ? nil : item.block,
                         modifiedUnixMillis: item.modifiedUnixMillis == .min ? nil : item.modifiedUnixMillis)
        }
        return nil
    }

    func stream(_ entry: Entry, into output: (Data) throws -> Void) throws {
        guard entry.readable, try ArchiveSink.extract(handle, index: entry.index, limit: entry.size, into: output) == entry.size
        else { throw Self.invalid }
    }

    func read(_ path: String, limit: UInt64) throws -> Data {
        while let entry = try next() {
            if entry.path != path { continue }
            guard entry.size <= limit else { throw ActionFailure.rejected("压缩包成员超过预览大小限制。") }
            var data = Data()
            try stream(entry) { data.append($0) }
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
