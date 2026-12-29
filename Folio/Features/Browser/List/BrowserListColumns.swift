import Foundation

/// Only identity and layout are persisted. Resolve titles, permissions and
/// current values again from the verified attribute snapshot.
struct FileListColumn: Identifiable, Equatable, Codable {
    enum ID: Hashable, Codable {
        case standard(FileViewColumn)
        case attribute(String)
    }

    let id: ID
    var width: Int

    init(_ id: ID, width: Int? = nil) {
        self.id = id
        let initial: Int = switch id {
        case .standard(.kind): 64
        case .standard(.size): 74
        case .standard(.modified): 144
        case .attribute: 120
        }
        self.width = min(480, max(56, width ?? initial))
    }

    // In a narrow split, the icon and suffix already identify the kind.
    // Only the automatic layout may defer a column to horizontal scrolling.
    func fits(available: CGFloat, split: Bool) -> Bool {
        switch id {
        case .attribute: true
        case .standard(.kind): available >= (split ? 510 : 380)
        case .standard(.size): available >= 300
        case .standard(.modified): available >= 510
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
        if let boardFieldID { result.append(FileListColumn(.attribute(boardFieldID))) }
        if case let .attribute(id) = calendarField, id != boardFieldID {
            result.append(FileListColumn(.attribute(id), width: 144))
        }
        result += FileViewColumn.allCases.filter(columns.contains).map { FileListColumn(.standard($0)) }
        return result
    }
}

/// One plan for the header and all rows at a given pane width. Grouped rows
/// can request a narrower width to account for their indentation.
struct BrowserListLayout {
    static let selectionControlWidth: CGFloat = 14
    static let selectionColumnWidth = selectionControlWidth + FolioVisualStyle.Spacing.medium

    let width: CGFloat
    let shown: [FileListColumn]
    let overflow: CGFloat
    let offset: CGFloat
    let extra: CGFloat
    let pins: ManualOrderSnapshot

    init(width: CGFloat, columns: [FileListColumn], split: Bool, automatic: Bool,
         flat: Bool, separatesFocus: Bool, horizontalOffset: CGFloat, pins: ManualOrderSnapshot) {
        self.width = width
        self.pins = pins
        let spacing = FolioVisualStyle.Spacing.medium
        let reserved: CGFloat = 160 + (separatesFocus ? Self.selectionColumnWidth : 0)
        func span(_ list: [FileListColumn]) -> CGFloat {
            list.reduce(0) { $0 + CGFloat($1.width) + spacing }
        }

        if flat {
            shown = FileViewColumn.allCases.filter {
                ($0 == .size && width >= 520) || ($0 == .modified && width >= 840)
            }.map { FileListColumn(.standard($0)) }
            overflow = 0
            offset = 0
            extra = 0
            return
        }

        let available = width - span(columns.filter { $0.attributeID != nil })
        let visible = automatic ? columns.filter { $0.fits(available: available, split: split) } : columns
        let visibleWidth = span(visible)
        overflow = max(0, span(columns) - min(width - reserved, visibleWidth))
        offset = min(horizontalOffset, overflow)
        shown = offset > 0 ? columns : visible
        extra = offset > 0 ? overflow : max(0, reserved + visibleWidth - width)
    }
}
