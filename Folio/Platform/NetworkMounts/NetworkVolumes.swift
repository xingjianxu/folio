import CryptoKit
import Darwin
import Foundation
import os

/// A path alone does not identify a mount. Remember the kernel's ID only within this boot.
struct VolumeReceipt: Codable, Equatable {
    let path: String
    let identity: String
    var valid: Bool {
        if path.hasPrefix(NetworkConnection.mountRoot.path + "/") {
            return UUID(uuidString: String(path.dropFirst(NetworkConnection.mountRoot.path.count + 1))) != nil
        }
        return path.hasPrefix("/Volumes/") && path.count > 9 &&
            !path.dropFirst(9).contains("/") && ![".", ".."].contains(String(path.dropFirst(9)))
    }
    var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
    func contains(_ candidate: String) -> Bool { candidate == path || candidate.hasPrefix(path + "/") }

    private static let boot: String = {
        var id = [CChar](repeating: 0, count: 64)
        var size = id.count
        guard sysctlbyname("kern.bootsessionuuid", &id, &size, nil, 0) == 0 else { return UUID().uuidString }
        return String(decoding: id.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }()

    static func current() -> [String: VolumeReceipt] {
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&buffer, MNT_NOWAIT)
        guard let buffer else { return [:] }
        defer { free(buffer) }
        var result = [String: VolumeReceipt]()
        for var volume in UnsafeBufferPointer(start: buffer, count: Int(count)) {
            let path = withUnsafeBytes(of: &volume.f_mntonname) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard path.hasPrefix("/Volumes/") || path.hasPrefix(NetworkConnection.mountRoot.path + "/") else { continue }
            let id = volume.f_fsid.val
            let kind = withUnsafeBytes(of: &volume.f_fstypename) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            let source = withUnsafeBytes(of: &volume.f_mntfromname) {
                Data(SHA256.hash(data: Data($0.prefix(while: { $0 != 0 })))).base64EncodedString()
            }
            result[path] = VolumeReceipt(path: path, identity: "\(boot)-\(id.0)-\(id.1)-\(kind)-\(source)")
        }
        return result
    }
}

/// Synchronous file workers also consult this table. Keep offline roots guarded even when
/// Finder removed a volume and an empty directory with its old name now exists.
enum NetworkVolumes {
    struct Entry: Equatable {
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
            try Task.checkCancellation()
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

    static func reserved(_ url: URL) -> Bool {
        let prefix = NetworkConnection.mountRoot.path + "/"
        guard url.path.hasPrefix(prefix) else { return false }
        let name = url.path.dropFirst(prefix.count).prefix(while: { $0 != "/" })
        return UUID(uuidString: String(name)) != nil
    }

    private static let mountPrefix = Data((NetworkConnection.mountRoot.path + "/").utf8)

    static func ftpVolume(for path: Data) -> VolumeReceipt? {
        guard path.starts(with: mountPrefix),
              let entry = known(String(decoding: path, as: UTF8.self)), entry.connection.kind == .ftp else { return nil }
        return entry.volume
    }

    static func known(_ url: URL) -> Entry? { known(url.path) }

    private static func known(_ path: String) -> Entry? {
        let prefix = path.hasPrefix("/Volumes/") ? "/Volumes/" : NetworkConnection.mountRoot.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let root = prefix + path.dropFirst(prefix.count).prefix(while: { $0 != "/" })
        return entries.withLock { $0[root] }
    }

    @discardableResult
    static func check(_ url: URL, writing: Bool = false) throws -> Entry? {
        guard let entry = known(url) else {
            if reserved(url) { throw MountFailure.offline }
            return nil
        }
        guard VolumeReceipt.current()[entry.volume.path] == entry.volume else { throw MountFailure.offline }
        if writing && entry.connection.readOnly { throw MountFailure("该网络卷以只读方式连接。") }
        return entry
    }
}
