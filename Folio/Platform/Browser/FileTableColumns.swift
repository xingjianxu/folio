#if os(macOS)
import AppKit

/// A stable identifier is independent of the localized title, displayed order
/// and availability of an attribute definition.
struct FileTableColumn: Equatable {
    enum Field: Hashable {
        case name, origin, folder, opened
        case file(FileListColumn.ID)

        var key: SortKey? {
            switch self {
            case .name: .name()
            case .file(.standard(.kind)): .kind
            case .file(.standard(.size)): .size
            case .file(.standard(.modified)): .modified
            case let .file(.archive(field)): .archive(field)
            default: nil
            }
        }

        var identifier: NSUserInterfaceItemIdentifier {
            let id: String = switch self {
            case let .file(.attribute(id)): "attribute." + id
            case .origin: "origin"
            case .folder: "folder"
            case .opened: "opened"
            case .name: "name"
            case let .file(.standard(column)): column.rawValue
            case let .file(.archive(column)): column.columnID
            }
            return NSUserInterfaceItemIdentifier(id)
        }

        var limits: ClosedRange<Int> {
            self == .name ? FileListColumn.nameWidths : FileListColumn.widths
        }

        var trailing: Bool {
            if case let .file(id) = self { return FileListColumn(id).alignsTrailing }
            return false
        }

        func label(_ item: BrowserItem) -> String? {
            switch self {
            case .name: item.name
            case .origin: item.flatOrigin?.label
            case .folder: item.recentFile?.url.deletingLastPathComponent().lastPathComponent
            case .opened: item.recentFile?.opened.formatted(date: .numeric, time: .omitted)
            case .file(.standard(.kind)): item.typeLabel
            case .file(.standard(.size)): item.kind == .file ? item.sizeLabel : ""
            case .file(.standard(.modified)): item.modifiedLabel
            case let .file(.archive(field)): field.label(for: item.resource)
            case .file(.attribute): nil
            }
        }
    }

    let field: Field
    var width: Int

    init(_ field: Field, _ width: Int) {
        self.field = field
        self.width = min(field.limits.upperBound, max(field.limits.lowerBound, width))
    }

    var fileColumn: FileListColumn? {
        if case let .file(id) = field { return FileListColumn(id, width: width) }
        return nil
    }
}

@MainActor
struct FileTableLayout {
    let columns: [FileTableColumn]
    let titles: [FileTableColumn.Field: String]
    let readOnly: Set<FileTableColumn.Field>
    let sortable: Bool
    let direction: SortDirection?
    let primary: String?
    let nameInset: CGFloat
    private let listing: DirectoryListing
    private let views: BrowserViews?
    private let viewID: UUID?
    private let temporaryChoices: [FileTableColumn]?

    init(browser: BrowserState, plan: BrowserListLayout, enabled: [FileListColumn],
         fields: [AttributeDefinitionRecord] = [], store: SavedViewStore = .shared) {
        listing = browser.listing
        views = BrowserViews(browser: browser, store: store)
        viewID = browser.namedViewID
        let recent = browser.showsRecentFiles
        let flat = browser.flatOptions
        let temporary = recent || flat != nil || (views == nil && !browser.isArchiveListing)
        sortable = browser.canSortAndGroupLocally
        primary = recent ? "opened" : sortable ? browser.sortSpec.primaryKey?.key.matchesColumnID : nil
        direction = recent ? .desc : sortable ? browser.sortSpec.primaryKey?.direction : nil
        let selection = browser.selectionMode.separatesFocus ? BrowserListLayout.selectionColumnWidth : 0
        nameInset = NativeFileTable.horizontalInset + 7 + selection

        let width = Int(plan.width.rounded(.down))
        let details: [FileTableColumn]
        let visible: [FileTableColumn]
        if recent {
            details = [FileTableColumn(.folder, min(250, width * 24 / 100)),
                       FileTableColumn(.opened, 115), FileTableColumn(.file(.standard(.size)), 80)]
            visible = zip(details, [480, 300, 570]).compactMap { width >= $1 ? $0 : nil }
        } else if flat != nil {
            let origin = FileTableColumn(.origin, width * 43 / 100)
            details = [origin, FileTableColumn(.file(.standard(.size)), 74),
                       FileTableColumn(.file(.standard(.modified)), 144)]
            visible = [origin] + plan.shown.map { FileTableColumn(.file($0.id), $0.width) }
        } else {
            details = enabled.map { FileTableColumn(.file($0.id), $0.width) }
            visible = plan.shown.map { FileTableColumn(.file($0.id), $0.width) }
        }
        temporaryChoices = temporary ? details : nil
        // A narrow pane defers lower-priority columns to the right. Keep them
        // in the table so that saving a drag never turns them into hidden fields.
        let available = width - visible.reduce(0) { $0 + $1.width }
        let fixed = temporary ? nil : browser.listNameWidth
        let name = FileTableColumn(.name, fixed ?? max(160 + Int(selection), available))
        let first = Set(visible.map(\.field))
        let automatic = [name] + visible + details.filter { !first.contains($0.field) }
        columns = temporary ? browser.temporaryColumns ?? automatic : automatic
        var labels: [FileTableColumn.Field: String] = [
            .name: "名称", .origin: flat?.mode == .grouped ? "按来源目录分组" : "来源目录",
            .folder: "所在文件夹", .opened: "上次打开"
        ]
        var locked = Set<FileTableColumn.Field>()
        for column in columns {
            guard let file = column.fileColumn else { continue }
            labels[column.field] = file.title(in: fields)
            if let field = fields.first(where: { $0.id == file.attributeID }),
               field.readOnly || field.valueType == .formula { locked.insert(column.field) }
        }
        titles = labels
        readOnly = locked
    }

    func choices(fields: [AttributeDefinitionRecord] = []) -> [FileTableColumn] {
        temporaryChoices ?? FileListColumn.choices(archive: views == nil, fields: fields).map {
            FileTableColumn(.file($0.id), $0.width)
        }
    }

    var supportsAttributes: Bool { temporaryChoices == nil && views != nil }

    func canEdit(in browser: BrowserState) -> Bool {
        browser.listing === listing && browser.namedViewID == viewID && browser.requestID == nil
            && browser.presentedKind == .list && (views?.canSave ?? true)
    }

    // A drag can only resize or permute the existing set. Visibility changes
    // have a separate path so a partial drag snapshot cannot hide a column.
    func save(_ result: [FileTableColumn], in browser: BrowserState) throws {
        guard result.first?.field == .name, result.count == columns.count,
              Set(result.map(\.field)) == Set(columns.map(\.field)) else {
            throw SavedViewStore.Problem.invalidSource
        }
        try persist(result, in: browser)
    }

    func toggle(_ field: FileTableColumn.Field, in browser: BrowserState,
                fields: [AttributeDefinitionRecord] = []) throws {
        guard field != .name else { throw SavedViewStore.Problem.invalidSource }
        var next = columns
        if let index = next.firstIndex(where: { $0.field == field }) {
            // Even an attribute whose definition disappeared can be removed.
            next.remove(at: index)
        } else if let added = choices(fields: fields).first(where: { $0.field == field }) {
            next.insert(added, at: 1)
        } else {
            throw SavedViewStore.Problem.invalidSource
        }
        try persist(next, in: browser)
    }

    func reset(in browser: BrowserState) throws {
        try persist(nil, in: browser)
    }

    private func persist(_ result: [FileTableColumn]?, in browser: BrowserState) throws {
        guard canEdit(in: browser) else { throw SavedViewStore.Problem.invalidSource }
        if temporaryChoices != nil {
            browser.temporaryColumns = result
        } else if browser.isArchiveListing {
            browser.listLayout = result?.compactMap(\.fileColumn)
            browser.listNameWidth = result?.first?.width
        } else if let views {
            try views.setListLayout(result?.compactMap(\.fileColumn), viewID: viewID, nameWidth: result?.first?.width)
        }
    }
}
#endif
