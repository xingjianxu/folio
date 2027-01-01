import Foundation

struct BrowserItem: Identifiable {
    enum Kind {
        case file
        case application
        case directory

        var systemImage: String {
            switch self {
            case .file: "doc"
            case .application: "app"
            case .directory: "folder"
            }
        }
    }

    let id: String
    let name: String
    let kind: Kind
    var byteCount: Int64?
    var modifiedAt: Date?
    var createdAt: Date?
    var durationMS: UInt64?
    var tagIDs: [String]?
    var attributes: [String: SortAttributeValue] = [:]
    var resource: FolioResource?
    var highlights: [Range<String.Index>] = []
    var matched = false
    var flatOrigin: FlatOrigin?
    var recentFile: RecentFile?

    var fileName: String { kind == .directory ? resource?.fileName ?? name : name }

    var isHidden: Bool { resource?.isHidden ?? name.hasPrefix(".") }

    var destination: BrowserLocation? {
        guard let resource, kind == .directory else { return nil }
        var location = FolioLocation()
        location.source = resource.id.source
        location.address = resource.address
        return BrowserLocation(location)
    }

    var typeLabel: String {
        if kind == .application { return "应用程序" }
        guard kind == .file else { return "文件夹" }
        let suffix = (name as NSString).pathExtension
        return suffix.isEmpty ? "文件" : suffix.uppercased()
    }

    var sizeLabel: String {
        byteCount?.formatted(.byteCount(style: .file)) ?? "—"
    }

    var modifiedLabel: String {
        modifiedAt?.formatted(date: .numeric, time: .shortened) ?? "—"
    }

    var accessedLabel: String {
        guard let millis = resource?.accessedUnixMillis else { return "—" }
        return Date(timeIntervalSince1970: Double(millis) / 1000).formatted(date: .numeric, time: .shortened)
    }
}

extension FolioResource {
    /// Keep the directory's directory identity for recursive operations. In the
    /// browser, a local application bundle is a single launchable item.
    nonisolated var browserKind: BrowserItem.Kind {
        guard case let .local(local) = address.value, local.kind == .directory else { return .file }
        #if os(macOS)
        if id.source.sourceID == "local",
           String(decoding: local.path.suffix(4), as: UTF8.self).lowercased() == ".app" {
            return .application
        }
        #endif
        return .directory
    }
}
