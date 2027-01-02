import AppKit
import Testing
@testable import Folio

struct SidebarStorageTests {
    @Test func distinguishesDiskImagesSDCardsAndNetworkShares() {
        #expect(SidebarStorage.category(local: true, internalDrive: true, removable: false, model: "SSD") == .internalDisks)
        #expect(SidebarStorage.category(local: true, internalDrive: false, removable: false, model: "SSD") == .externalDisks)
        #expect(SidebarStorage.category(local: true, internalDrive: true, removable: true, model: nil) == .externalDisks)
        #expect(SidebarStorage.category(local: true, internalDrive: false, removable: true, model: "Disk Image") == .diskImages)
        #expect(SidebarStorage.category(local: false, internalDrive: false, removable: false, model: nil) == .network)
    }

    @Test func sidebarMountActionIconsAreAvailableAndDistinct() {
        let mount = SidebarMountAction.mount
        let unmount = SidebarMountAction.unmount
        #expect(mount != unmount)
        #expect(mount.title == "挂载")
        #expect(unmount.title == "卸载")
        #expect(mount.showsSlash == false)
        #expect(unmount.showsSlash == true)
        #expect(mount.rotationDegrees == -45)
        #expect(unmount.rotationDegrees == -45)
        #expect(NSImage(systemSymbolName: mount.symbol, accessibilityDescription: nil) != nil)
        #expect(NSImage(systemSymbolName: unmount.symbol, accessibilityDescription: nil) != nil)
    }

    @Test func networkVolumeSymbolsMatchKnownProtocolsAndFallBackForUnknownVolumes() {
        let symbols = NetworkProtocol.allCases.map(\.sidebarSymbol)
        #expect(Set(symbols).count == NetworkProtocol.allCases.count)
        #expect(symbols.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil })
        let url = URL(filePath: "/Volumes/Share")
        for (fileSystem, expected) in [("smbfs", NetworkProtocol.smb), ("ftp", .ftp), ("sshfs", .sftp)] {
            let entry = SidebarStorage.Entry(place: .network, url: url, title: "Share",
                                             networkProtocol: NetworkProtocol(fileSystemType: fileSystem))
            #expect(entry.symbol == expected.sidebarSymbol)
        }
        let unknown = SidebarStorage.Entry(place: .network, url: url, title: "Share",
                                           networkProtocol: NetworkProtocol(fileSystemType: "nfs"))
        #expect(unknown.symbol == SidebarPlace.network.symbol)
    }

    @Test func rootIsNotRepeatedAndHiddenCategoriesStayAbsent() async {
        let empty = await SidebarStorage.read([])
        #expect(empty.rows(for: .internalDisks, showingComputer: false).isEmpty)
        let snapshot = await SidebarStorage.read([.internalDisks, .externalDisks])
        #expect(snapshot.rows(for: .network, showingComputer: false).isEmpty)
        let drives: [SidebarPlace] = [.internalDisks, .externalDisks]
        let original = drives.flatMap { snapshot.rows(for: $0, showingComputer: false) }
        #expect(original.filter { $0.url.path == "/" }.count == 1)
        let filtered = drives.flatMap { snapshot.rows(for: $0, showingComputer: true) }
        #expect(filtered.map(\.id) == original.filter { $0.url.path != "/" }.map(\.id))
    }

    @Test func cloudEntriesRequireAvailableVisibleDirectories() throws {
        let library = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: library) }
        let cloud = library.appending(path: "CloudStorage/Work")
        let iCloud = library.appending(path: "Mobile Documents/com~apple~CloudDocs")
        let all: Set<SidebarPlace> = [.iCloud, .cloudStorage]
        #expect(SidebarStorage.cloudDrives(in: library, enabled: all).isEmpty)
        for folder in [iCloud, cloud, library.appending(path: "CloudStorage/.cache")] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data().write(to: library.appending(path: "CloudStorage/readme"))
        let entries = SidebarStorage.cloudDrives(in: library, enabled: all)
        #expect(entries.map(\.place) == [.iCloud, .cloudStorage])
        #expect(entries.map(\.url.lastPathComponent) == [iCloud.lastPathComponent, cloud.lastPathComponent])
        #expect(SidebarStorage.cloudDrives(in: library, enabled: [.cloudStorage]).map(\.place) == [.cloudStorage])
        try files.removeItem(at: cloud)
        #expect(SidebarStorage.cloudDrives(in: library, enabled: all).map(\.place) == [.iCloud])
    }
}
