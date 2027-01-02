import Darwin
import Foundation

/// Capability profile of a mounted filesystem volume queried via `statfs` and
/// `ATTR_VOL_CAPABILITIES`. Used to select native copy, clone, and atomic
/// publish strategies across APFS, HFS+, exFAT/FAT32, SMB, and FUSE mounts.
struct VolumeCapabilities: Equatable, Sendable {
    let device: dev_t
    let isLocal: Bool
    let fsType: String
    let supportsPersistentObjectIDs: Bool
    let supportsClone: Bool
    let supportsRenameExcl: Bool
    let supportsRenameSwap: Bool
    let supportsNativeXattr: Bool
    let supportsACL: Bool
    let supportsPermissions: Bool
    let isCaseSensitive: Bool

    var isFATFamily: Bool {
        fsType == "exfat" || fsType == "msdos"
    }

    private struct CapabilitiesBuffer {
        var length: UInt32 = 0
        var capabilities = vol_capabilities_attr_t()
    }

    static func of(_ url: URL) -> VolumeCapabilities {
        let target: URL
        var info = stat()
        if lstat(url.path, &info) == 0 {
            // `statfs` follows symlinks; a symlink always resides on its parent directory's volume.
            if (info.st_mode & S_IFMT) == S_IFLNK {
                let parent = url.deletingLastPathComponent()
                guard lstat(parent.path, &info) == 0 else {
                    return fallback(device: info.st_dev)
                }
                target = parent
            } else {
                target = url
            }
        } else {
            let parent = url.deletingLastPathComponent()
            guard lstat(parent.path, &info) == 0 else {
                return fallback(device: 0)
            }
            target = parent
        }
        return query(at: target, device: info.st_dev)
    }

    static func of(descriptor fd: Int32, path: Data = Data()) -> VolumeCapabilities {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return fallback(device: 0) }
        return query(descriptor: fd, device: info.st_dev, path: path)
    }

    private static func query(at url: URL, device: dev_t) -> VolumeCapabilities {
        var fs = statfs()
        let hasStatfs = url.withUnsafeFileSystemRepresentation { name -> Bool in
            guard let name else { return false }
            return statfs(name, &fs) == 0
        }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        var buffer = CapabilitiesBuffer()
        let hasCaps = url.withUnsafeFileSystemRepresentation { name -> Bool in
            guard let name else { return false }
            return getattrlist(name, &attributes, &buffer, MemoryLayout<CapabilitiesBuffer>.size,
                               UInt32(FSOPT_NOFOLLOW)) == 0 &&
                Int(buffer.length) >= MemoryLayout<CapabilitiesBuffer>.size
        }
        return make(device: device, url: url, path: LocalFiles.path(of: url),
                    statfs: hasStatfs ? fs : nil,
                    capabilities: hasCaps ? buffer.capabilities : nil)
    }

    private static func query(descriptor fd: Int32, device: dev_t, path: Data) -> VolumeCapabilities {
        var fs = statfs()
        let hasStatfs = fstatfs(fd, &fs) == 0
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        var buffer = CapabilitiesBuffer()
        let hasCaps = fgetattrlist(fd, &attributes, &buffer, MemoryLayout<CapabilitiesBuffer>.size, 0) == 0 &&
            Int(buffer.length) >= MemoryLayout<CapabilitiesBuffer>.size
        let url = path.isEmpty ? nil : URL(filePath: String(decoding: path, as: UTF8.self))
        return make(device: device, url: url, path: path,
                    statfs: hasStatfs ? fs : nil,
                    capabilities: hasCaps ? buffer.capabilities : nil)
    }

    private static func make(device: dev_t, url: URL?, path: Data, statfs: statfs?,
                             capabilities: vol_capabilities_attr_t?) -> VolumeCapabilities {
        let isKernelLocal = statfs.map { ($0.f_flags & UInt32(MNT_LOCAL)) != 0 } ?? true
        let fsType: String
        if var fs = statfs {
            fsType = withUnsafeBytes(of: &fs.f_fstypename) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self).lowercased()
            }
        } else {
            fsType = ""
        }
        let isFAT = fsType == "exfat" || fsType == "msdos"
        let isFTP = !path.isEmpty && NetworkVolumes.ftpVolume(for: path) != nil
        let isKnownNetwork = url.map { NetworkVolumes.known($0) != nil } ?? isFTP

        func formatCap(_ flag: Int32, default fallbackValue: Bool) -> Bool {
            guard let caps = capabilities else { return fallbackValue }
            let mask = UInt32(bitPattern: flag)
            guard (caps.valid.0 & mask) != 0 else { return fallbackValue }
            return (caps.capabilities.0 & mask) != 0
        }

        func interfaceCap(_ flag: Int32, default fallbackValue: Bool) -> Bool {
            guard let caps = capabilities else { return fallbackValue }
            let mask = UInt32(bitPattern: flag)
            guard (caps.valid.1 & mask) != 0 else { return fallbackValue }
            return (caps.capabilities.1 & mask) != 0
        }

        let persistentIDs = formatCap(VOL_CAP_FMT_PERSISTENTOBJECTIDS, default: !isFAT)
        let caseSensitive = formatCap(VOL_CAP_FMT_CASE_SENSITIVE, default: false)
        let noPermissions = formatCap(VOL_CAP_FMT_NO_PERMISSIONS, default: isFAT || isFTP)
        let clone = interfaceCap(VOL_CAP_INT_CLONE, default: false) && !isFAT && !isFTP
        let renameExcl = interfaceCap(VOL_CAP_INT_RENAME_EXCL, default: false) && !isFAT && !isFTP
        let renameSwap = interfaceCap(VOL_CAP_INT_RENAME_SWAP, default: false) && !isFAT && !isFTP
        let nativeXattr = interfaceCap(VOL_CAP_INT_EXTENDED_ATTR, default: false) && !isFAT && !isFTP
        let acl = interfaceCap(VOL_CAP_INT_EXTENDED_SECURITY, default: false) && !isFAT && !isFTP

        return VolumeCapabilities(
            device: device,
            isLocal: isKernelLocal && !isKnownNetwork,
            fsType: fsType,
            supportsPersistentObjectIDs: persistentIDs,
            supportsClone: clone,
            supportsRenameExcl: renameExcl,
            supportsRenameSwap: renameSwap,
            supportsNativeXattr: nativeXattr,
            supportsACL: acl,
            supportsPermissions: !noPermissions && !isFAT && !isFTP,
            isCaseSensitive: caseSensitive
        )
    }

    private static func fallback(device: dev_t) -> VolumeCapabilities {
        VolumeCapabilities(
            device: device,
            isLocal: true,
            fsType: "",
            supportsPersistentObjectIDs: true,
            supportsClone: false,
            supportsRenameExcl: false,
            supportsRenameSwap: false,
            supportsNativeXattr: false,
            supportsACL: false,
            supportsPermissions: true,
            isCaseSensitive: false
        )
    }
}
