import CryptoKit
import Darwin
import Foundation
import os

/// A path alone does not identify a mount. Remember the kernel's ID only within this boot.
struct VolumeReceipt: Codable, Equatable, Sendable {
    let path: String
    let identity: String
    var valid: Bool {
        guard let root = Self.rootPrefix(for: path) else { return false }
        return NetworkConnection.isMountName(String(decoding: path.utf8.dropFirst(root.utf8.count), as: UTF8.self))
    }
    var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
    func contains(_ candidate: String) -> Bool {
        candidate == path || Self.relativePath(candidate, under: path) != nil
    }

    static func relativePath(_ candidate: String, under root: String) -> String? {
        let separator = UInt8(ascii: "/")
        let rootParts = root.utf8.split(separator: separator, omittingEmptySubsequences: false)
        let parts = candidate.utf8.split(separator: separator, maxSplits: rootParts.count, omittingEmptySubsequences: false)
        // Compare complete components as strings so equivalent Unicode spellings still refer to the same mount.
        guard parts.count == rootParts.count + 1, let relative = parts.last,
              zip(rootParts, parts).allSatisfy({ String(decoding: $0.0, as: UTF8.self) == String(decoding: $0.1, as: UTF8.self) })
        else { return nil }
        return String(decoding: relative, as: UTF8.self)
    }

    private static let folioPrefix = NetworkConnection.mountRoot.path + "/"
    private static let systemPrefix = "/Volumes/"

    static func rootPrefix(for path: String) -> String? {
        // A name can start with a combining mark. Match the filesystem separator by byte.
        if path.utf8.starts(with: folioPrefix.utf8) { return folioPrefix }
        if path.utf8.starts(with: systemPrefix.utf8) { return systemPrefix }
        return nil
    }

    private static let boot: String = {
        var id = [CChar](repeating: 0, count: 64)
        var size = id.count
        guard sysctlbyname("kern.bootsessionuuid", &id, &size, nil, 0) == 0 else { return UUID().uuidString }
        return String(decoding: id.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }()

    private static func make(from volume: inout statfs) -> VolumeReceipt? {
        let path = withUnsafeBytes(of: &volume.f_mntonname) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard rootPrefix(for: path) != nil else {
            return nil
        }
        let id = volume.f_fsid.val
        let kind = withUnsafeBytes(of: &volume.f_fstypename) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let source = withUnsafeBytes(of: &volume.f_mntfromname) {
            Data(SHA256.hash(data: Data($0.prefix(while: { $0 != 0 })))).base64EncodedString()
        }
        return VolumeReceipt(path: path, identity: "\(boot)-\(id.0)-\(id.1)-\(kind)-\(source)")
    }

    /// O(1) per-path lookup via `lstat` + `statfs` avoiding full mount-table enumeration and hashing.
    static func at(_ mountPath: String) -> VolumeReceipt? {
        var info = stat()
        guard lstat(mountPath, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        var fs = statfs()
        guard statfs(mountPath, &fs) == 0 else { return nil }
        guard let receipt = make(from: &fs), receipt.path == mountPath else { return nil }
        return receipt
    }

    static func current() -> [String: VolumeReceipt] {
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&buffer, MNT_NOWAIT)
        guard let buffer else { return [:] }
        defer { free(buffer) }
        var result = [String: VolumeReceipt]()
        for var volume in UnsafeBufferPointer(start: buffer, count: Int(count)) {
            if let receipt = make(from: &volume) {
                result[receipt.path] = receipt
            }
        }
        return result
    }
}

/// Synchronous file workers also consult this table. Keep offline roots guarded even when
/// Finder removed a volume and an empty directory with its old name now exists.
enum NetworkVolumes {
    struct Entry: Equatable, Sendable {
        let connection: NetworkConnection
        let volume: VolumeReceipt
        var ftp: FTPControl? { connection.kind == .ftp ? FTPControl(connection) : nil }
    }
    private static let entries = OSAllocatedUnfairLock(initialState: [String: Entry]())
    static func register(_ entry: Entry) {
        entries.withLock { $0[entry.volume.path] = entry }
    }

    /// Start a fresh scan so a failed bulk read cannot leak a partial listing.
    static func readNames(in directory: URL) throws -> [String] {
        guard let stream = opendir(directory.path) else { throw LocalFiles.error() }
        defer { closedir(stream) }
        var names = [String]()
        while true {
            try BlockingIO.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw LocalFiles.error() }
                return names
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            guard let name, !name.isEmpty, !name.contains("/") else { throw DirectoryFailure(.io) }
            if name != "." && name != ".." { names.append(name) }
        }
    }

    private static let mountPrefix = Data((NetworkConnection.mountRoot.path + "/").utf8)

    static func ftpVolume(for path: Data) -> VolumeReceipt? {
        guard path.starts(with: mountPrefix),
              let entry = known(String(decoding: path, as: UTF8.self)), entry.connection.kind == .ftp else { return nil }
        return entry.volume
    }

    static func known(_ url: URL) -> Entry? { known(url.path) }

    private static func known(_ path: String) -> Entry? {
        guard let prefix = VolumeReceipt.rootPrefix(for: path) else { return nil }
        let name = path.utf8.dropFirst(prefix.utf8.count).prefix(while: { $0 != UInt8(ascii: "/") })
        let root = prefix + String(decoding: name, as: UTF8.self)
        return entries.withLock { $0[root] }
    }

    @discardableResult
    static func check(_ url: URL, writing: Bool = false) throws -> Entry? {
        guard let entry = known(url) else { return nil }
        guard VolumeReceipt.at(entry.volume.path) == entry.volume else { throw MountFailure.offline }
        if writing && entry.connection.readOnly { throw MountFailure("该网络卷以只读方式连接。") }
        return entry
    }
}
