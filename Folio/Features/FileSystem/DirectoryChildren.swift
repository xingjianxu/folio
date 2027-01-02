import Darwin
import Foundation

/// Keep the displayed parent path and use path-based metadata when the volume
/// or entry cannot supply the same information as lstat and access.
struct DirectoryChild {
    let url: URL
    private var metadata: stat?
    private var userAccess: UInt32?

    func resource(source: FolioSourceKey, canDelete: Bool) throws -> FolioResource {
        if let metadata {
            return LocalFiles.resource(at: url, source: source, info: metadata, rememberLocation: false,
                                       canDelete: canDelete, userAccess: userAccess)
        }
        return try LocalFiles.resource(at: url, source: source, rememberLocation: false, canDelete: canDelete)
    }

    static func list(in directory: URL) throws -> [DirectoryChild] {
        if try NetworkVolumes.check(directory) == nil, let entries = try bulkList(in: directory) { return entries }
        return try LocalFiles.children(of: directory).map { DirectoryChild(url: $0) }
    }

    private static func bulkList(in directory: URL) throws -> [DirectoryChild]? {
        // ATTR_CMN_USERACCESS uses effective credentials. access(2) uses real credentials.
        guard getuid() == geteuid(), getgid() == getegid() else { return nil }
        let fd = directory.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) } ?? -1
        }
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var volume = statfs()
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              withUnsafeBytes(of: volume.f_fstypename, { $0.starts(with: "apfs\0".utf8) }) else { return nil }

        var attrs = attrlist()
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32([
            ATTR_CMN_NAME, ATTR_CMN_DEVID, ATTR_CMN_OBJTYPE, ATTR_CMN_CRTIME, ATTR_CMN_MODTIME,
            ATTR_CMN_ACCTIME, ATTR_CMN_FLAGS, ATTR_CMN_USERACCESS, ATTR_CMN_FILEID
        ].reduce(0, |))
        attrs.fileattr = UInt32(ATTR_FILE_LINKCOUNT | ATTR_FILE_DATALENGTH)

        var entries: [DirectoryChild] = []
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 << 10, alignment: 8)
        defer { buffer.deallocate() }
        while true {
            try Task.checkCancellation()
            let count = getattrlistbulk(fd, &attrs, buffer.baseAddress!, buffer.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { return entries }

            let bytes = UnsafeRawBufferPointer(buffer)
            var offset = 0
            for _ in 0..<count {
                guard offset <= bytes.count - MemoryLayout<UInt32>.size else { return nil }
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                guard length >= 32, length <= bytes.count - offset else { return nil }
                let record = UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + length)])
                guard let (entry, name, type) = Self.entry(record, in: directory, requested: attrs) else { return nil }
                offset += length
                // FileManager hides AppleDouble-named regular files, but includes directories and links.
                if name.utf8.starts(with: "._".utf8) {
                    guard let type else { return nil }
                    if type == VREG.rawValue { continue }
                }
                entries.append(entry)
            }
        }
    }

    private static func entry(_ record: UnsafeRawBufferPointer, in directory: URL,
                              requested: attrlist) -> (DirectoryChild, String, fsobj_type_t?)? {
        // A record starts with its length, the returned bitmap and the relative name reference.
        let returned = record.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
        guard returned.commonattr & UInt32(ATTR_CMN_NAME) != 0 else { return nil }
        let referenceOffset = 4 + MemoryLayout<attribute_set_t>.size
        let reference = record.loadUnaligned(fromByteOffset: referenceOffset, as: attrreference_t.self)
        let start = referenceOffset + Int(reference.attr_dataoffset)
        let length = Int(reference.attr_length)
        guard start >= 32, length > 1, start <= record.count - length, record[start + length - 1] == 0,
              let name = String(bytes: record[start..<(start + length - 1)], encoding: .utf8),
              name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else { return nil }

        let typeFields = UInt32(ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE)
        let type = start >= 40 && returned.commonattr & typeFields == typeFields
            ? record.loadUnaligned(fromByteOffset: 36, as: fsobj_type_t.self) : nil
        var entry = DirectoryChild(url: directory.appending(component: name, directoryHint: .notDirectory))
        // Directory entries may be mount points or APFS firmlinks. Resolve their
        // metadata through the displayed path, as well as links and special objects.
        guard returned.commonattr == requested.commonattr, returned.fileattr == requested.fileattr,
              start >= 116, type == VREG.rawValue
        else { return (entry, name, type) }

        // Common attributes are packed in bitmap order, followed by file attributes.
        var info = stat()
        info.st_mode = mode_t(S_IFREG)
        info.st_dev = record.loadUnaligned(fromByteOffset: 32, as: dev_t.self)
        info.st_birthtimespec = record.loadUnaligned(fromByteOffset: 40, as: timespec.self)
        info.st_mtimespec = record.loadUnaligned(fromByteOffset: 56, as: timespec.self)
        info.st_atimespec = record.loadUnaligned(fromByteOffset: 72, as: timespec.self)
        info.st_flags = record.loadUnaligned(fromByteOffset: 88, as: UInt32.self)
        entry.userAccess = record.loadUnaligned(fromByteOffset: 92, as: UInt32.self)
        info.st_ino = record.loadUnaligned(fromByteOffset: 96, as: ino_t.self)
        info.st_nlink = nlink_t(clamping: record.loadUnaligned(fromByteOffset: 104, as: UInt32.self))
        info.st_size = record.loadUnaligned(fromByteOffset: 108, as: off_t.self)
        entry.metadata = info
        return (entry, name, type)
    }
}
