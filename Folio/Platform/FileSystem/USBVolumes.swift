import DiskArbitration
import Foundation
import IOKit
import Observation

/// Remembers USB volumes that macOS has made visible, including while they are
/// unmounted. Physical removal ends that lifetime.
@MainActor
@Observable
final class USBVolumes {
    struct Volume: Identifiable {
        let id: UInt64
        let title: String
        let url: URL?
        fileprivate let device: String
    }

    private(set) var volumes: [UInt64: Volume] = [:]
    private(set) var busy: Set<UInt64> = []
    private let session: DASession?
    var isMonitoring: Bool { session != nil }

    init() {
        session = DASessionCreate(nil)
        guard let session else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let volumeKeys = [kDADiskDescriptionVolumePathKey as String, kDADiskDescriptionVolumeNameKey as String]
        DARegisterDiskDescriptionChangedCallback(session, nil, volumeKeys as CFArray, { disk, _, context in
            MainActor.assumeIsolated {
                Unmanaged<USBVolumes>.fromOpaque(context!).takeUnretainedValue().refresh(disk)
            }
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { disk, context in
            MainActor.assumeIsolated {
                Unmanaged<USBVolumes>.fromOpaque(context!).takeUnretainedValue().remove(disk)
            }
        }, context)
        DASessionSetDispatchQueue(session, .main)
    }

    isolated deinit {
        if let session { DASessionSetDispatchQueue(session, nil) }
    }

    nonisolated static func id(for disk: DADisk, description: [String: Any]) -> UInt64? {
        guard description[kDADiskDescriptionDeviceProtocolKey as String] as? String == "USB",
              description[kDADiskDescriptionVolumeMountableKey as String] as? Bool == true,
              description[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false else { return nil }
        return mediaID(DADiskCopyIOMedia(disk))
    }

    private nonisolated static func mediaID(_ media: io_service_t) -> UInt64? {
        guard media != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(media) }
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS else { return nil }
        return id
    }

    func rememberVisible(_ entries: [SidebarStorage.Entry]) {
        guard let session else { return }
        for entry in entries {
            guard let id = entry.usbID,
                  let disk = DADiskCreateFromVolumePath(nil, session, entry.url as CFURL),
                  let description = DADiskCopyDescription(disk) as? [String: Any],
                  Self.id(for: disk, description: description) == id,
                  let path = description[kDADiskDescriptionVolumePathKey as String] as? URL,
                  Self.isBrowsable(path),
                  let name = DADiskGetBSDName(disk) else { continue }
            volumes[id] = Volume(id: id, title: entry.title, url: path, device: String(cString: name))
        }
    }

    func setMounted(_ mount: Bool, for volume: Volume, onFailure: @escaping (String) -> Void) {
        guard let session, volumes[volume.id] != nil, !busy.contains(volume.id) else { return }
        guard let disk = DADiskCreateFromBSDName(nil, session, volume.device),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              Self.id(for: disk, description: description) == volume.id else {
            volumes.removeValue(forKey: volume.id)
            onFailure("磁盘已离开，或 macOS 无法再识别该宗卷。")
            return
        }

        let isMounted = description[kDADiskDescriptionVolumePathKey as String] != nil
        guard isMounted != mount else {
            refresh(disk)
            return
        }
        busy.insert(volume.id)
        let operation = Operation { [weak self] error in
            guard let self else { return }
            self.busy.remove(volume.id)
            if let current = DADiskCreateFromBSDName(nil, session, volume.device) {
                self.refresh(current, expectedID: volume.id)
            }
            if let error { onFailure(error) }
        }
        let context = Unmanaged.passRetained(operation).toOpaque()
        let complete: DADiskMountCallback = { _, dissenter, context in
            MainActor.assumeIsolated {
                let operation = Unmanaged<Operation>.fromOpaque(context!).takeRetainedValue()
                operation.finish(dissenter.map { USBVolumes.message(for: $0) })
            }
        }
        if mount {
            DADiskMount(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), complete, context)
        } else {
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), complete, context)
        }
    }

    private func refresh(_ disk: DADisk, expectedID: UInt64? = nil) {
        guard let description = DADiskCopyDescription(disk) as? [String: Any],
              let id = Self.id(for: disk, description: description),
              expectedID == nil || id == expectedID, let volume = volumes[id] else { return }
        let url = description[kDADiskDescriptionVolumePathKey as String] as? URL
        if let url, !Self.isBrowsable(url) {
            volumes.removeValue(forKey: id)
            return
        }
        let title = description[kDADiskDescriptionVolumeNameKey as String] as? String ?? volume.title
        volumes[id] = Volume(id: id, title: title, url: url, device: volume.device)
    }

    private func remove(_ disk: DADisk) {
        guard let name = DADiskGetBSDName(disk) else { return }
        let device = String(cString: name)
        // BSD names can be reused before a SwiftUI scan and the removal event
        // have both completed. Keep any replacement with a live I/O media ID.
        let currentMedia = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, device))
        let currentID = Self.mediaID(currentMedia)
        volumes = volumes.filter { id, volume in volume.device != device || id == currentID }
    }

    private static func isBrowsable(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsBrowsableKey]).volumeIsBrowsable) != false
    }

    nonisolated static func message(for dissenter: DADissenter) -> String {
        let status = DADissenterGetStatus(dissenter)
        // Disk Arbitration can return a POSIX error encoded by mach/error.h's unix_err.
        let unixErrorSubsystem: DAReturn = 3 << 14
        if status == kDAReturnBusy || status == (unixErrorSubsystem | EBUSY) {
            return "宗卷正在使用。关闭正在访问该宗卷的文件或应用后再试。"
        }
        if let message = DADissenterGetStatusString(dissenter) { return message as String }
        return "macOS 拒绝了这次操作（错误 \(status)）。"
    }

    private final class Operation {
        let finish: (String?) -> Void

        init(finish: @escaping (String?) -> Void) {
            self.finish = finish
        }
    }
}
