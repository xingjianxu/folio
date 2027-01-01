import DiskArbitration
import Foundation

extension NetworkProtocol {
    init?(fileSystemType: String?) {
        switch fileSystemType {
        case "smbfs": self = .smb
        case "ftp", "ftpfs": self = .ftp
        case "sshfs": self = .sftp
        default: return nil
        }
    }

    var sidebarSymbol: String {
        switch self {
        case .smb: "server.rack"
        case .ftp: "arrow.up.arrow.down.circle"
        case .sftp: "lock.shield"
        }
    }
}

struct SidebarStorage {
    struct Entry: Identifiable, Sendable {
        let place: SidebarPlace
        let url: URL
        let title: String
        let networkProtocol: NetworkProtocol?
        var usbID: UInt64?
        var id: URL { url }
        var symbol: String { networkProtocol?.sidebarSymbol ?? place.symbol }
    }

    private var entries: [SidebarPlace: [Entry]] = [:]

    func rows(for place: SidebarPlace, showingComputer: Bool) -> [Entry] {
        let rows = entries[place] ?? []
        // The root volume and “本机” point at the same path. Switching the
        // shortcut on or off should not have to wait for another disk scan.
        return showingComputer ? rows.filter { $0.url.path != "/" } : rows
    }

    static let volumes: Set<SidebarPlace> = [.internalDisks, .externalDisks, .diskImages, .network]
    static let categories = volumes.union([.iCloud, .cloudStorage])

    static func category(local: Bool, internalDrive: Bool, removable: Bool, model: String?) -> SidebarPlace {
        if !local { return .network }
        // Disk images also advertise removable media. APFS images use a virtual interface.
        if model == "Disk Image" { return .diskImages }
        return internalDrive && !removable ? .internalDisks : .externalDisks
    }

    @concurrent
    static func read(_ enabled: Set<SidebarPlace>) async -> Self {
        var entries: [Entry] = []
        if !enabled.isDisjoint(with: volumes) {
            entries = mountedVolumes(enabled)
        }
        if enabled.contains(.iCloud) || enabled.contains(.cloudStorage) {
            entries += cloudDrives(in: .libraryDirectory, enabled: enabled)
        }
        entries.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return Self(entries: Dictionary(grouping: entries, by: \.place))
    }

    private static func mountedVolumes(_ enabled: Set<SidebarPlace>) -> [Entry] {
        let keys: Set<URLResourceKey> = [
            .volumeIsBrowsableKey, .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey,
            .volumeLocalizedNameKey, .volumeTypeNameKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                         options: .skipHiddenVolumes) ?? []
        let session = DASessionCreate(nil)
        return urls.compactMap { url in
            guard !Task.isCancelled,
                  let info = try? url.resourceValues(forKeys: keys), info.volumeIsBrowsable != false,
                  let local = info.volumeIsLocal else { return nil }
            var model: String?
            var usbID: UInt64?
            if local, let session, let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL),
               let description = DADiskCopyDescription(disk) as? [String: Any] {
                model = description[kDADiskDescriptionDeviceModelKey as String] as? String
                usbID = USBVolumes.id(for: disk, description: description)
            }
            let place = category(local: local, internalDrive: info.volumeIsInternal == true,
                                 removable: info.volumeIsRemovable == true, model: model)
            guard enabled.contains(place) else { return nil }
            return Entry(place: place, url: url, title: info.volumeLocalizedName ?? url.lastPathComponent,
                         networkProtocol: place == .network ? NetworkProtocol(fileSystemType: info.volumeTypeName) : nil,
                         usbID: place == .externalDisks ? usbID : nil)
        }
    }

    static func cloudDrives(in library: URL, enabled: Set<SidebarPlace>) -> [Entry] {
        var entries: [Entry] = []
        if enabled.contains(.iCloud) {
            let url = library.appending(path: "Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                entries.append(Entry(place: .iCloud, url: url, title: SidebarPlace.iCloud.title, networkProtocol: nil))
            }
        }
        if enabled.contains(.cloudStorage) {
            let root = library.appending(component: "CloudStorage", directoryHint: .isDirectory)
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .localizedNameKey]
            let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
                                                                   options: .skipsHiddenFiles)
            for url in urls ?? [] {
                guard let info = try? url.resourceValues(forKeys: keys), info.isDirectory == true else { continue }
                entries.append(Entry(place: .cloudStorage, url: url, title: info.localizedName ?? url.lastPathComponent,
                                     networkProtocol: nil))
            }
        }
        return entries
    }
}
