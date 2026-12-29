import SwiftUI

enum SidebarPlace: String, CaseIterable, Codable, Sendable {
    case home, desktop, downloads, documents, applications, pictures, music, movies, publicFolder, library
    case iCloud, cloudStorage, computer, internalDisks, externalDisks, diskImages, network, recent, trash

    var title: String {
        switch self {
        case .home: "个人目录"
        case .desktop: "桌面"
        case .downloads: "下载"
        case .documents: "文稿"
        case .applications: "应用程序"
        case .pictures: "图片"
        case .music: "音乐"
        case .movies: "影片"
        case .publicFolder: "公共目录"
        case .library: "资源库"
        case .iCloud: "iCloud 云盘"
        case .cloudStorage: "其他云盘"
        case .computer: "本机"
        case .internalDisks: "内置磁盘"
        case .externalDisks: "外置磁盘"
        case .diskImages: "磁盘映像"
        case .network: "网络卷"
        case .recent: "最近访问"
        case .trash: "废纸篓"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .desktop: "desktopcomputer"
        case .downloads: "arrow.down.circle"
        case .documents: "doc"
        case .applications: "square.grid.2x2"
        case .pictures: "photo"
        case .music: "music.note"
        case .movies: "film"
        case .publicFolder: "person.2"
        case .library: "books.vertical"
        case .iCloud: "icloud"
        case .cloudStorage: "cloud"
        case .computer: "laptopcomputer"
        case .internalDisks: "internaldrive"
        case .externalDisks: "externaldrive"
        case .diskImages: "opticaldisc"
        case .network: "network"
        case .recent: "clock"
        case .trash: "trash"
        }
    }
}

/// A row represents a built-in place or an entire class of mounted volumes.
/// Only stable identifiers belong in a profile, including for hidden rows.
struct SidebarLocationSettings: Equatable {
    private(set) var order = SidebarPlace.allCases
    var visible: Set<SidebarPlace> = [
        .home, .desktop, .downloads, .documents, .applications, .iCloud, .computer,
        .externalDisks, .diskImages, .network, .trash
    ]

    var enabled: [SidebarPlace] { order.filter(visible.contains) }

    mutating func move(from offsets: IndexSet, to destination: Int) {
        order.move(fromOffsets: offsets, toOffset: destination)
    }

    mutating func move(_ place: SidebarPlace, onto target: SidebarPlace) {
        guard place != target, let from = order.firstIndex(of: place), let to = order.firstIndex(of: target) else { return }
        move(from: IndexSet(integer: from), to: from < to ? to + 1 : to)
    }

    typealias Fields = [String: [String]]
    var fields: Fields {
        ["order": order.map(\.rawValue), "visible": enabled.map(\.rawValue)]
    }

    init() {}

    init?(fields: Fields) {
        guard fields.count == 2, let ids = fields["order"], let shown = fields["visible"],
              ids.count == SidebarPlace.allCases.count, Set(ids) == Set(SidebarPlace.allCases.map(\.rawValue)),
              Set(shown).isSubset(of: ids), Set(shown).count == shown.count else { return nil }
        order = ids.compactMap(SidebarPlace.init(rawValue:))
        visible = Set(shown.compactMap(SidebarPlace.init(rawValue:)))
    }
}

extension SettingsProfile {
    var locationItems: SidebarLocationSettings {
        guard case .locationItems(let settings) = self[.locationItems] else { return .init() }
        return settings
    }
}

extension SettingsStore {
    func editLocations(_ change: (inout SidebarLocationSettings) -> Void) throws {
        var items = active.locationItems
        change(&items)
        if items != active.locationItems { try update([.locationItems: .locationItems(items)]) }
    }
}
