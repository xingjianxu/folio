import Foundation

enum ArchiveColumn: String, CaseIterable, Hashable, Codable, Sendable {
    case packed, ratio, encrypted

    var title: String {
        switch self {
        case .packed: "压缩后大小"
        case .ratio: "压缩率"
        case .encrypted: "加密状态"
        }
    }

    var columnID: String { "archive." + rawValue }

    func label(for file: FolioResource?) -> String {
        guard let file else { return "—" }
        switch self {
        case .packed:
            guard let bytes = file.archivePackedBytes else { return "—" }
            return Int64(clamping: bytes).formatted(.byteCount(style: .file))
        case .ratio:
            guard let ratio = file.archiveCompressionRatio else { return "—" }
            return ratio.formatted(.percent.precision(.fractionLength(1)))
        case .encrypted:
            guard let encrypted = file.archiveEncrypted else { return "—" }
            if file.capabilities.list { return encrypted ? "含加密项" : "—" }
            return encrypted ? "已加密" : "未加密"
        }
    }

    static var columns: [FileListColumn] { allCases.map { FileListColumn(.archive($0)) } }
}

extension BrowserState {
    var listColumns: [FileListColumn] {
        if isArchiveListing { return archiveListColumns }
        if showsRecentFiles || flatOptions != nil { return FileViewConfiguration().listColumns }
        if viewSource == nil { return FileViewConfiguration(columns: viewColumns).listColumns }
        return viewConfiguration.listColumns
    }

    var usesAutomaticListColumns: Bool {
        listLayout == nil || showsRecentFiles || flatOptions != nil
    }

    func inheritArchiveColumns(from parent: BrowserState) {
        viewColumns = parent.viewColumns
        listNameWidth = parent.listNameWidth
        // Local attribute values never belong to a member of an archive.
        listLayout = parent.listLayout.map { _ in
            parent.viewConfiguration.listColumns.filter { $0.attributeID == nil }
        }
    }

    var archiveListColumns: [FileListColumn] {
        FileViewConfiguration(columns: viewColumns, listLayout: listLayout).listColumns
    }
}

/// Only identity and layout are persisted. Resolve titles, permissions and
/// current values again from the verified attribute snapshot.
struct FileListColumn: Identifiable, Equatable, Codable {
    enum ID: Hashable, Codable {
        case standard(FileViewColumn)
        case archive(ArchiveColumn)
        case attribute(String)
    }

    static let nameWidths = 140...4096
    static let widths = 56...480

    static func choices(archive: Bool, fields: [AttributeDefinitionRecord]) -> [FileListColumn] {
        FileViewColumn.allCases.map { FileListColumn(.standard($0)) }
            + (archive ? ArchiveColumn.columns : fields.map { FileListColumn(.attribute($0.id)) })
    }

    let id: ID
    var width: Int

    init(_ id: ID, width: Int? = nil) {
        self.id = id
        let initial: Int = switch id {
        case .standard(.kind): 64
        case .standard(.size): 74
        case .standard(.modified), .standard(.accessed): 144
        case .archive(.packed): 92
        case .archive(.ratio), .archive(.encrypted): 76
        case .attribute: 120
        }
        self.width = min(Self.widths.upperBound, max(Self.widths.lowerBound, width ?? initial))
    }

    // In a narrow split, the icon and suffix already identify the kind.
    // Only the automatic layout may defer a column to horizontal scrolling.
    func fits(available: CGFloat, split: Bool) -> Bool {
        switch id {
        case .attribute: true
        case .standard(.kind): available >= (split ? 510 : 380)
        case .standard(.size): available >= 300
        case .standard(.modified), .standard(.accessed): available >= 510
        case .archive(.packed): available >= 610
        case .archive(.ratio): available >= 700
        case .archive(.encrypted): available >= 790
        }
    }

    var alignsTrailing: Bool {
        switch id {
        case .standard(.size), .standard(.modified), .standard(.accessed), .archive: true
        default: false
        }
    }

    var attributeID: String? {
        if case let .attribute(id) = id { return id }
        return nil
    }

    func title(in fields: [AttributeDefinitionRecord]) -> String {
        switch id {
        case .standard(.kind): "类型"
        case .standard(.size): "大小"
        case .standard(.modified): "修改时间"
        case .standard(.accessed): "访问时间"
        case let .archive(column): column.title
        case let .attribute(id):
            fields.first { $0.id == id }.map(BrowserCalendar.label) ?? "属性不可用"
        }
    }
}

extension FileViewConfiguration {
    var listColumns: [FileListColumn] {
        if let listLayout {
            var seen = Set<FileListColumn.ID>()
            return listLayout.filter { seen.insert($0.id).inserted }.map { FileListColumn($0.id, width: $0.width) }
        }
        var result: [FileListColumn] = []
        if kind != .list, let boardFieldID { result.append(FileListColumn(.attribute(boardFieldID))) }
        if kind != .list, case let .attribute(id) = calendarField, id != boardFieldID {
            result.append(FileListColumn(.attribute(id), width: 144))
        }
        result += FileViewColumn.allCases.filter(columns.contains).map { FileListColumn(.standard($0)) }
        return result
    }
}

/// Initial visible columns. AppKit manages horizontal scrolling and overflow.
struct BrowserListLayout {
    static let selectionControlWidth: CGFloat = 14
    static let selectionColumnWidth = selectionControlWidth + FolioVisualStyle.Spacing.medium

    let width: CGFloat
    let shown: [FileListColumn]

    init(width: CGFloat, columns: [FileListColumn], split: Bool, automatic: Bool) {
        self.width = width
        let available = width - columns.filter { $0.attributeID != nil }.reduce(0) {
            $0 + CGFloat($1.width) + FolioVisualStyle.Spacing.medium
        }
        shown = automatic ? columns.filter { $0.fits(available: available, split: split) } : columns
    }
}
