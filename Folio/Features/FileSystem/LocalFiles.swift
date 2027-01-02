import CryptoKit
import Darwin
import Foundation
import os

extension FolioResource {
    /// File operations and visibility rules use the directory entry, even when Finder shows a translation.
    var fileName: String {
        guard case let .local(local) = address.value, local.kind == .directory,
              let slash = local.path.lastIndex(of: 0x2F), slash + 1 < local.path.endIndex else { return displayName }
        return String(decoding: local.path[(slash + 1)...], as: UTF8.self)
    }
}

enum LocalFiles {
    /// Hints only. Every open must compare the descriptor identity with the requested ID.
    private struct Locations {
        var recent: [FolioResourceID: URL] = [:]
        var previous: [FolioResourceID: URL] = [:]

        mutating func record(_ id: FolioResourceID, at url: URL) {
            if recent.count >= 32_000 {
                previous = recent
                recent = [:]
            }
            recent[id] = url
        }
    }
    private static let locations = OSAllocatedUnfairLock(initialState: Locations())

    static func path(of url: URL) -> Data {
        url.withUnsafeFileSystemRepresentation { name in
            guard let name else { return Data() }
            var count = strlen(name)
            while count > 1 && name[count - 1] == 47 { count -= 1 }
            return Data(bytes: name, count: count)
        }
    }

    static func url(_ address: FolioAddress) throws -> URL {
        try address.validate()
        guard case let .local(local) = address.value else { throw DirectoryFailure(.unsupported) }
        let path = local.path + [0]
        return path.withUnsafeBytes { bytes in
            URL(fileURLWithFileSystemRepresentation: bytes.bindMemory(to: CChar.self).baseAddress!,
                isDirectory: false, relativeTo: nil)
        }
    }

    /// Foundation URL enumeration resolves aliases such as /var to /private/var.
    /// Build child paths from the displayed folder so saved addresses, PTY working
    /// directories and file operations all refer to the same spelling.
    static func children(of directory: URL, includeDotUnderscore: Bool = false) throws -> [URL] {
        let entries: [String]
        if includeDotUnderscore {
            // FileManager filters even ordinary files named "._…". Let the archiver
            // inspect the actual header before dropping an AppleDouble sidecar.
            let mount = try NetworkVolumes.check(directory)
            entries = try NetworkVolumes.readNames(in: directory)
            guard try NetworkVolumes.check(directory) == mount else { throw MountFailure.offline }
        } else {
            entries = try names(in: directory)
        }
        return entries.map {
            directory.appending(component: $0, directoryHint: .notDirectory)
        }
    }

    static func names(in directory: URL) throws -> [String] {
        let mount = try NetworkVolumes.check(directory)
        do {
            return try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            // On FSKit, bulk enumeration can return EINVAL when a whole batch
            // consists of AppleDouble sidecars. Retry only that specific failure.
            guard let mount, mount.connection.kind != .smb,
                  let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError,
                  cause.domain == NSPOSIXErrorDomain, cause.code == EINVAL else { throw error }
            let names = try NetworkVolumes.readNames(in: directory)
            guard try NetworkVolumes.check(directory) == mount else { throw MountFailure.offline }
            return names
        }
    }

    static func url(for id: FolioResourceID) throws -> URL {
        if let url = locations.withLock({ $0.recent[id] ?? $0.previous[id] }),
           let info = try? metadata(url), identity(info, path: path(of: url)) == id.objectID {
            return url
        }

        // An open gallery follows a renamed inode. Fixed references still go
        // through resolve(_:), which requires both path and identity to match.
        let components = id.objectID.split(separator: ":")
        guard components.count == 3, let device = Int32(components[0]), let inode = UInt64(components[1])
        else { throw DirectoryFailure(.stale) }
        var volume = fsid_t(val: (device, 0))
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fsgetpath(&name, name.count, &volume, inode) > 0 else { throw DirectoryFailure(.stale) }
        let moved = URL(fileURLWithFileSystemRepresentation: name, isDirectory: false, relativeTo: nil)
        let info = try metadata(moved)
        guard identity(info, path: path(of: moved)) == id.objectID else { throw DirectoryFailure(.stale) }
        locations.withLock { $0.record(id, at: moved) }
        return moved
    }

    static func remember(_ item: FolioResource) {
        guard let url = try? url(item.address) else { return }
        locations.withLock { $0.record(item.id, at: url) }
    }

    static func resolve(_ reference: FolioActionSource) throws -> URL {
        let location = try url(reference.address)
        let current = try resource(at: location, source: reference.id.source)
        guard current.id == reference.id, current.address == reference.address else { throw DirectoryFailure(.stale) }
        return location
    }

    static func metadata(_ url: URL) throws -> stat {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { name -> Int32 in
            guard let name else { return -1 }
            return lstat(name, &info)
        }
        guard result == 0 else { throw error() }
        return info
    }

    static func error() -> DirectoryFailure {
        switch errno {
        case EACCES, EPERM: DirectoryFailure(.accessDenied)
        case ENOENT, ENOTDIR, ELOOP: DirectoryFailure(.stale)
        default: DirectoryFailure(.io)
        }
    }

    static func supportsPersistentObjectIDs(for fd: Int32) -> Bool {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        struct Buffer {
            var length: UInt32 = 0
            var capabilities = vol_capabilities_attr_t()
        }
        var buffer = Buffer()
        guard fgetattrlist(fd, &attributes, &buffer, MemoryLayout<Buffer>.size, 0) == 0 else { return true }
        let flag = UInt32(VOL_CAP_FMT_PERSISTENTOBJECTIDS)
        guard buffer.capabilities.valid.0 & flag != 0 else { return true }
        return buffer.capabilities.capabilities.0 & flag != 0
    }

    static func supportsPersistentObjectIDs(at url: URL) -> Bool {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        struct Buffer {
            var length: UInt32 = 0
            var capabilities = vol_capabilities_attr_t()
        }
        var buffer = Buffer()
        let result = url.withUnsafeFileSystemRepresentation { name -> Int32 in
            guard let name else { return -1 }
            return getattrlist(name, &attributes, &buffer, MemoryLayout<Buffer>.size, UInt32(FSOPT_NOFOLLOW))
        }
        guard result == 0 else { return true }
        let flag = UInt32(VOL_CAP_FMT_PERSISTENTOBJECTIDS)
        guard buffer.capabilities.valid.0 & flag != 0 else { return true }
        return buffer.capabilities.capabilities.0 & flag != 0
    }

    static func objectIdentity(_ info: stat, path: Data) -> String {
        // rclone synthesizes birth time from mtime. Writing a file or adding a
        // child can change it without changing the inode on this mount.
        if let volume = NetworkVolumes.ftpVolume(for: path) {
            return "\(info.st_dev):\(info.st_ino):\(volume.identity)"
        }
        let birth = info.st_birthtimespec
        return "\(info.st_dev):\(info.st_ino):\(birth.tv_sec * 1_000_000_000 + birth.tv_nsec)"
    }

    static func identity(_ info: stat, path: Data) -> String {
        var id = objectIdentity(info, path: path)
        if info.st_mode & S_IFMT != S_IFDIR, info.st_nlink > 1 {
            id += ":" + SHA256.hash(data: path).prefix(16).map { String(format: "%02x", $0) }.joined()
        }
        return id
    }

    static func version(at url: URL) throws -> String {
        try version(metadata(url))
    }

    static func version(_ info: stat) -> String {
        let changed = info.st_ctimespec
        let modified = info.st_mtimespec
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(changed.tv_sec):\(changed.tv_nsec):\(modified.tv_sec):\(modified.tv_nsec)"
    }

    static func directoryDisplayName(_ name: String, at path: @autoclosure () -> String) -> String {
        guard name.utf8.count > ".localized".utf8.count, name.lowercased().hasSuffix(".localized") else { return name }
        let displayName = FileManager.default.displayName(atPath: path())
        return displayName.isEmpty ? name : displayName
    }

    static func resource(at url: URL, source: FolioSourceKey, rememberLocation: Bool = true) throws -> FolioResource {
        let info = try metadata(url)
        let path = path(of: url)
        let kind: FolioLocalAddress.Kind
        switch info.st_mode & S_IFMT {
        case S_IFDIR: kind = .directory
        case S_IFREG: kind = .file
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        var item = FolioResource()
        item.id.objectID = identity(info, path: path)
        item.id.source = source
        item.address.local.path = path
        item.address.local.kind = kind
        let name = path.count == 1 ? "/" : url.lastPathComponent
        item.displayName = kind == .directory ? directoryDisplayName(name, at: url.path) : name
        item.isHidden = name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0
        if kind == .file { item.sizeBytes = UInt64(max(info.st_size, 0)) }
        item.modifiedUnixMillis = Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec / 1_000_000)
        let accessed = info.st_atimespec
        if accessed.tv_sec != 0 || accessed.tv_nsec != 0 {
            item.accessedUnixMillis = Int64(accessed.tv_sec) * 1000 + Int64(accessed.tv_nsec / 1_000_000)
        } else if let date = try? url.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate {
            // A zero stat value may represent an unavailable value or the Unix epoch.
            item.accessedUnixMillis = Int64(date.timeIntervalSince1970 * 1000)
        }
        let directory = kind == .directory
        let flags = directory ? X_OK : 0
        let canRead = kind == .symlink || (kind != .other && access(url.path, R_OK | flags) == 0)
        let canWrite = (directory || kind == .file) && access(url.path, W_OK | flags) == 0
        let canDelete = path.count > 1 && access(url.deletingLastPathComponent().path, W_OK | X_OK) == 0
        item.capabilities = .init(list: directory && canRead, read: canRead, write: canWrite,
                                  addReference: true, delete: canDelete, restore: canDelete,
                                  createSymlink: directory && canWrite)
        if rememberLocation { locations.withLock { [id = item.id] in $0.record(id, at: url) } }
        return item
    }
}
