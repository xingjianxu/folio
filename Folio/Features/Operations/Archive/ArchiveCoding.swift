import Darwin
import Foundation

/// Only these named in-process readers are enabled. Never invoke external
/// filters, restore arbitrary path metadata or materialize links from archives.
final class ArchiveReader {
    static let invalid = ActionFailure.rejected("无法验证压缩包，请检查格式、密码和文件完整性。")
    private let handle: OpaquePointer
    private let descriptor: Int32

    private var zstandard: ArchiveZstandard?

    struct Entry {
        let path: String
        let directory: Bool
        let readable: Bool
        let locked: Bool
        let size: UInt64
    }

    init(_ url: URL, password: String = "") throws {
        guard let handle = archive_read_new() else { throw Self.invalid }
        self.handle = handle
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        descriptor = fd
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Self.invalid }
        // A nonzero result can mean that libarchive would run an external filter.
        guard archive_read_support_filter_gzip(handle) == 0, archive_read_support_filter_bzip2(handle) == 0,
              archive_read_support_filter_xz(handle) == 0 else { throw Self.invalid }
        archive_read_support_format_zip(handle)
        archive_read_support_format_tar(handle)
        archive_read_support_format_7zip(handle)
        archive_read_support_format_rar(handle)
        archive_read_support_format_rar5(handle)
        if !password.isEmpty && archive_read_add_passphrase(handle, password) != 0 { throw Self.invalid }
        var signature: UInt32 = 0
        if pread(fd, &signature, 4, 0) == 4 && signature.littleEndian == 0xfd2fb528 {
            zstandard = try ArchiveZstandard(fd)
            try zstandard?.attach(to: handle)
        } else {
            guard archive_read_open_fd(handle, fd, 64 * 1024) == 0 else { throw Self.invalid }
        }
    }

    deinit {
        archive_read_free(handle)
        if descriptor >= 0 { close(descriptor) }
    }

    var format: String {
        switch archive_format(handle) & 0xff0000 {
        case 0x50000: return "ZIP"
        case 0x30000: return "TAR"
        case 0xe0000: return "7z"
        case 0xd0000: return "RAR"
        case 0x100000: return "RAR5"
        default: return archive_format_name(handle).map(String.init(cString:)) ?? ""
        }
    }

    func next() throws -> Entry? {
        while true {
            try Task.checkCancellation()
            var entry: OpaquePointer?
            let status = archive_read_next_header(handle, &entry)
            if status == 1 {
                if let zstandard { while try zstandard.next() > 0 {} }
                return nil
            }
            guard status == 0, let entry,
                  let name = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry),
                  var path = String(validatingCString: name) else { throw Self.invalid }
            let mode = archive_entry_filetype(entry)
            let folder = mode == S_IFDIR
            while path.hasPrefix("./") { path.removeFirst(2) }
            if folder && (path.isEmpty || path == ".") { continue }
            if path.hasSuffix("/") { path.removeLast() }
            let parts = path.components(separatedBy: "/")
            let size = archive_entry_size(entry)
            guard !path.contains("\\"), !path.hasPrefix("/"), !path.isEmpty, size >= 0,
                  parts.count <= 128, parts.allSatisfy(FileScheduler.validLeaf) else { throw Self.invalid }
            let readable = mode == S_IFREG && archive_entry_hardlink(entry) == nil
            return Entry(path: path, directory: folder, readable: readable, locked: archive_entry_is_encrypted(entry) > 0,
                         size: UInt64(size))
        }
    }

    /// Reading through EOF also checks the final checksum / authentication
    /// trailer. Do not publish the temporary output on a short or excess read.
    func stream(_ entry: Entry, into output: (Data) throws -> Void) throws {
        guard entry.readable else { throw Self.invalid }
        var data = Data(count: 256 * 1024)
        var total: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let count = data.withUnsafeMutableBytes { archive_read_data(handle, $0.baseAddress, $0.count) }
            guard count >= 0 else { throw Self.invalid }
            if count == 0 { break }
            total += UInt64(count)
            guard total <= entry.size else { throw Self.invalid }
            try output(data.prefix(count))
        }
        guard total == entry.size else { throw Self.invalid }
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

final class ArchiveWriter {
    private let handle: OpaquePointer
    private let descriptor: Int32
    private var layout = ArchiveLayout()

    init(_ url: URL, options: FolioArchiveOptions, password: String) throws {
        guard let handle = archive_write_new() else { throw ArchiveReader.invalid }
        self.handle = handle
        descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0, archive_write_set_format_zip(handle) == 0 else { throw ArchiveReader.invalid }
        let level = options.hasLevel ? options.level : 6
        let compression = level == 0 ? "zip:compression=store" : "zip:compression-level=\(level)"
        guard archive_write_set_options(handle, compression) == 0 else { throw ArchiveReader.invalid }
        if options.encrypted {
            guard !password.isEmpty, archive_write_set_options(handle, "zip:encryption=aes256") == 0,
                  archive_write_set_passphrase(handle, password) == 0 else { throw ArchiveReader.invalid }
        }
        guard archive_write_open_fd(handle, descriptor) == 0 else { throw ArchiveReader.invalid }
    }

    deinit {
        archive_write_free(handle)
        if descriptor >= 0 { close(descriptor) }
    }

    private func header(_ path: String, folder: Bool, size: UInt64) throws {
        try layout.insert(path, folder: folder)
        guard let entry = archive_entry_new() else { throw ArchiveReader.invalid }
        defer { archive_entry_free(entry) }
        archive_entry_set_pathname_utf8(entry, folder ? path + "/" : path)
        archive_entry_set_mode(entry, folder ? S_IFDIR | 0o755 : S_IFREG | 0o644)
        archive_entry_set_size(entry, folder ? 0 : Int64(size))
        archive_entry_set_mtime(entry, time(nil), 0)
        guard archive_write_header(handle, entry) == 0 else { throw ArchiveReader.invalid }
    }

    private func write(_ bytes: Data) throws {
        try bytes.withUnsafeBytes {
            guard archive_write_data(handle, $0.baseAddress, $0.count) == $0.count else { throw ArchiveReader.invalid }
        }
    }

    func append(_ file: URL, path: String) throws {
        try Task.checkCancellation()
        let info = try LocalFiles.metadata(file)
        let folder = info.st_mode & S_IFMT == S_IFDIR
        guard folder || info.st_mode & S_IFMT == S_IFREG else { throw DirectoryFailure(.unsupported) }
        try header(path, folder: folder, size: UInt64(info.st_size))
        if !folder {
            let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw LocalFiles.error() }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            var current = stat()
            guard fstat(fd, &current) == 0, LocalFiles.version(current) == LocalFiles.version(info) else {
                throw FileTransfer.changed
            }
            var left = info.st_size
            while left > 0 {
                try Task.checkCancellation()
                guard let bytes = try input.read(upToCount: Int(min(left, 256 * 1024))), !bytes.isEmpty else {
                    throw FileTransfer.changed
                }
                try write(bytes)
                left -= Int64(bytes.count)
            }
        }
        guard archive_write_finish_entry(handle) == 0 else { throw ArchiveReader.invalid }
        if folder {
            for child in try FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                try append(child, path: path + "/" + child.lastPathComponent)
            }
        }
        guard try LocalFiles.version(at: file) == LocalFiles.version(info) else { throw FileTransfer.changed }
    }

    func append(_ entry: ArchiveReader.Entry, from archive: ArchiveReader, path: String) throws {
        try header(path, folder: entry.directory, size: entry.size)
        if !entry.directory { try archive.stream(entry, into: write) }
        guard archive_write_finish_entry(handle) == 0 else { throw ArchiveReader.invalid }
    }

    func closeAndVerify(_ url: URL, password: String) throws {
        guard archive_write_close(handle) == 0, fsync(descriptor) == 0 else { throw ArchiveReader.invalid }
        let reader = try ArchiveReader(url, password: password)
        var checked = ArchiveLayout()
        while let item = try reader.next() {
            try checked.insert(item.path, folder: item.directory)
            if !item.directory { try reader.stream(item) { _ in } }
        }
        guard checked.members == layout.members else { throw ArchiveReader.invalid }
    }
}
