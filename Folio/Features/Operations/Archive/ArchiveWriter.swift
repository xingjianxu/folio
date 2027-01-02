import Darwin
import Foundation

private extension ArchiveFormat {
    var handler: UInt8 {
        switch self {
        case .zip: 1
        case .seven: 7
        case .tar: 0xee
        case .gzip: 0xef
        case .bzip2: 2
        case .xz: 0x0c
        }
    }
}

final class ArchiveWriter {
    private struct Source {
        let url: URL
        let version: String
    }

    private let handle: OpaquePointer
    private let stagingHandle: FileHandle
    private let options: FolioArchiveOptions
    private var layout = ArchiveLayout()
    private var names = WindowsZIPNames()
    var adjustedNames: Bool { names.adjusted }
    private var sources: [Source?] = []
    private var original: ArchiveReader?
    private var tar: FileHandle?

    init(_ url: URL, options: FolioArchiveOptions, password: String) throws {
        guard !options.encrypted || (options.format.supportsEncryption && !password.isEmpty),
              let writer = fa_writer() else { throw ArchiveReader.invalid }
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { fa_free(writer); throw LocalFiles.error() }
        self.stagingHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        self.handle = writer
        self.options = options
    }

    deinit { fa_free(handle) }

    func append(_ url: URL, path: String) throws {
        try BlockingIO.checkCancellation()
        let info = try LocalFiles.metadata(url)
        let folder = info.st_mode & S_IFMT == S_IFDIR
        guard folder || info.st_mode & S_IFMT == S_IFREG else { throw DirectoryFailure(.unsupported) }
        let path = options.quickZIP == true ? names.allocate(path) : path
        try layout.insert(path, folder: folder)
        guard fa_add(handle, path, folder, folder ? 0 : UInt64(info.st_size), .max) else { throw ArchiveReader.invalid }
        sources.append(Source(url: url, version: LocalFiles.version(info)))
        if folder {
            for child in try LocalFiles.children(of: url, includeDotUnderscore: options.quickZIP == true) {
                if options.quickZIP == true, try Self.isMacMetadata(child) { continue }
                try append(child, path: path + "/" + child.lastPathComponent)
            }
        }
    }

    private static func isMacMetadata(_ child: URL) throws -> Bool {
        let name = child.lastPathComponent
        guard name == ".DS_Store" || name == "__MACOSX" || name.hasPrefix("._") else { return false }
        let kind = try LocalFiles.metadata(child).st_mode & S_IFMT
        if name == ".DS_Store" { return kind == S_IFREG }
        if name == "__MACOSX" { return kind == S_IFDIR }
        // A project file may legitimately start with "._". Check the AppleDouble magic.
        guard kind == S_IFREG else { return false }
        let fd = open(child.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw LocalFiles.error() }
        defer { close(fd) }
        var magic = [UInt8](repeating: 0, count: 4)
        let count = read(fd, &magic, 4)
        guard count >= 0 else { throw LocalFiles.error() }
        return count == 4 && magic == [0, 5, 0x16, 7]
    }

    func append(_ entry: ArchiveReader.Entry, from reader: ArchiveReader, path: String) throws {
        try layout.insert(path, folder: entry.directory)
        // A user may be viewing an unmarked ZIP under a different code page.
        // Preserve the original bytes and metadata unless the path itself changed.
        let newPath = path.utf8.elementsEqual(entry.path.utf8) ? nil : path
        guard original == nil || original === reader,
              fa_add(handle, newPath, entry.directory, entry.size, entry.index) else { throw ArchiveReader.invalid }
        original = reader
        sources.append(nil)
    }

    // Open each source on demand, revalidating the exact descriptor passed to
    // 7-Zip. Even a large folder does not keep one descriptor per file open.
    private func descriptor(at index: Int) -> Int32 {
        if let tar { return dup(tar.fileDescriptor) }
        guard sources.indices.contains(index), let source = sources[index] else { return -1 }
        let fd = open(source.url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return -1 }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, LocalFiles.version(info) == source.version else {
            close(fd)
            return -1
        }
        return fd
    }

    private func write(_ writer: OpaquePointer, to output: FileHandle, format: ArchiveFormat, password: String) throws {
        let method = options.method ?? format.methods.first ?? ""
        let ok = fa_write(writer, output.fileDescriptor, format.handler, options.hasLevel ? options.level : 6,
                          method, options.encrypted ? password : "", options.hideNames == true,
                          original?.handle, { context, index in
            guard let context else { return -1 }
            return Unmanaged<ArchiveWriter>.fromOpaque(context).takeUnretainedValue().descriptor(at: Int(index))
        }, Unmanaged.passUnretained(self).toOpaque(), { BlockingIO.isCancelled })
        try BlockingIO.checkCancellation()
        guard ok else { throw ArchiveReader.invalid }
    }

    func closeStaging() throws { try stagingHandle.close() }

    func closeAndVerify(_ url: URL, password: String) throws {
        if options.format == .tar || options.format.supportsEncryption {
            try write(handle, to: stagingHandle, format: options.format, password: password)
        } else {
            let intermediate = try archiveScratch()
            try write(handle, to: intermediate, format: .tar, password: "")
            let size = try intermediate.seekToEnd()
            try intermediate.seek(toOffset: 0)
            tar = intermediate
            guard let compressor = fa_writer() else { throw ArchiveReader.invalid }
            defer { fa_free(compressor) }
            guard fa_add(compressor, "Archive.tar", false, size, .max) else { throw ArchiveReader.invalid }
            try write(compressor, to: stagingHandle, format: options.format, password: "")
            tar = nil
        }
        for case let source? in sources {
            try BlockingIO.checkCancellation()
            guard try LocalFiles.version(at: source.url) == source.version else { throw FileTransfer.changed }
        }
        try stagingHandle.synchronize()
        let reader = try ArchiveReader(url, password: password, encoding: original?.encodingChoice ?? .automatic)
        guard reader.headerEncrypted == (options.hideNames == true) else { throw ArchiveReader.invalid }
        var checked = ArchiveLayout()
        while let item = try reader.next() {
            try checked.insert(item.path, folder: item.directory)
            if !item.directory {
                // An empty 7z entry has no data stream to encrypt.
                if item.size > 0 || options.format != .seven {
                    guard item.locked == options.encrypted else { throw ArchiveReader.invalid }
                }
                try reader.stream(item) { _ in }
            }
        }
        guard checked.members == layout.members else { throw ArchiveReader.invalid }
    }
}
