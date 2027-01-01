#if os(macOS)
import AppKit
import SwiftUI

private extension FolioTheme {
    // SwiftUI's resolved CTFont is unavailable on macOS 14 and 15.
    func measurementFont(metadata: Bool) -> NSFont {
        let size = listRows.listFontSize ?? NSFont.systemFontSize
        let points = metadata ? max(10, size - 1) : size
        let base = metadata ? NSFont.monospacedDigitSystemFont(ofSize: points, weight: .regular)
                            : NSFont.systemFont(ofSize: points)
        let design: NSFontDescriptor.SystemDesign
        switch fontDesign {
        case .monospaced: return NSFont.monospacedSystemFont(ofSize: points, weight: .regular)
        case .rounded: design = .rounded
        case .serif: design = .serif
        default: return base
        }
        guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return NSFont(descriptor: descriptor, size: points) ?? base
    }
}

private final class FileHeaderCell: NSTableHeaderCell {
    static let ascendingIndicator = makeSortIndicator(.asc)
    static let descendingIndicator = makeSortIndicator(.desc)

    var leading: CGFloat = 0

    private static func makeSortIndicator(_ direction: SortDirection) -> NSImage {
        // AppKit fits indicator images into a square. Include vertical padding
        // in the image so the chevron keeps its shallow angle in the header.
        let rise: CGFloat = direction == .asc ? 2.25 : -2.25
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.midX - 3.25, y: rect.midY - rise))
            path.line(to: NSPoint(x: rect.midX, y: rect.midY + rise))
            path.line(to: NSPoint(x: rect.midX + 3.25, y: rect.midY - rise))
            path.lineWidth = 0.85
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor.labelColor.withAlphaComponent(0.68).setStroke()
            path.stroke()
            return true
        }
        image.accessibilityDescription = direction.title
        return image
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        var rect = cellFrame
        rect.origin.x += leading
        rect.size.width = max(0, rect.width - leading - 4)
        super.drawInterior(withFrame: rect, in: controlView)
    }
}

final class FileTableHeader: NSTableHeaderView {
    private(set) var trackingColumns = false

    override func menu(for event: NSEvent) -> NSMenu? {
        (tableView as? BrowserOutline)?.columnMenu()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let tableView else { return }
        NSColor.separatorColor.setFill()
        for index in tableView.tableColumns.indices {
            let rect = headerRect(ofColumn: index)
            if dirtyRect.intersects(rect) {
                NSRect(x: rect.maxX - 1, y: rect.minY + 4, width: 1, height: max(0, rect.height - 8)).fill()
            }
        }
    }

    // AppKit tracks both resizing and reordering inside mouseDown. Only
    // commit the finished gesture. Auto-layout, view switches and rollback
    // must never generate a preference write.
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        guard let table = tableView as? BrowserOutline, let source = table.source,
              let layout = source.columns else { return super.mouseDown(with: event) }
        let before = table.displayedColumns
        trackingColumns = true
        super.mouseDown(with: event)
        trackingColumns = false
        let after = table.displayedColumns
        guard before != after else { return }
        do {
            guard table.source?.browser === source.browser, table.source?.columns?.columns == layout.columns else {
                throw SavedViewStore.Problem.invalidSource
            }
            try layout.save(after, in: source.browser)
        } catch {
            if let current = table.source { table.applyColumns(current) }
            source.columnError?(error.localizedDescription)
        }
    }
}

final class FileColumn: NSTableColumn {
    let field: FileTableColumn.Field

    init(_ field: FileTableColumn.Field) {
        self.field = field
        super.init(identifier: field.identifier)
        headerCell = FileHeaderCell(textCell: "")
        minWidth = CGFloat(field.limits.lowerBound)
        maxWidth = CGFloat(field.limits.upperBound)
        resizingMask = .userResizingMask
        isEditable = false
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

extension BrowserOutline {
    var displayedColumns: [FileTableColumn] {
        tableColumns.compactMap {
            guard let column = $0 as? FileColumn else { return nil }
            return FileTableColumn(column.field, Int(column.width.rounded()))
        }
    }

    func applyColumns(_ source: NativeFileTable) {
        guard let layout = source.columns else { return }
        if (headerView as? FileTableHeader)?.trackingColumns == true { return }
        if !(headerView is FileTableHeader) {
            columnAutoresizingStyle = .noColumnAutoresizing
            allowsColumnReordering = true
            allowsColumnResizing = true
            enclosingScrollView?.hasHorizontalScroller = true
            headerView = FileTableHeader(frame: NSRect(x: 0, y: 0, width: bounds.width, height: 24))
        }
        let ids = Set(layout.columns.map { $0.field.identifier })
        for column in tableColumns where !ids.contains(column.identifier) { removeTableColumn(column) }
        for (index, spec) in layout.columns.enumerated() {
            let field = spec.field
            let column: FileColumn
            if let existing = tableColumn(withIdentifier: field.identifier) as? FileColumn {
                column = existing
            } else {
                column = FileColumn(field)
                addTableColumn(column)
            }
            if index == 0 { outlineTableColumn = column }
            let position = self.column(withIdentifier: column.identifier)
            if position != index { moveColumn(position, toColumn: index) }
            if column.width != CGFloat(spec.width) { column.width = CGFloat(spec.width) }
            let title = layout.titles[field] ?? ""
            let locked = layout.readOnly.contains(field)
            let direction = layout.primary == column.identifier.rawValue ? layout.direction : nil
            let cell = column.headerCell
            (cell as? FileHeaderCell)?.leading = field == .name ? layout.nameInset - 2 : 4
            cell.alignment = field.trailing ? .right : .left
            column.title = locked ? title + " 🔒" : title
            cell.setAccessibilityLabel(title)
            cell.setAccessibilityValue(direction?.title ?? "")
            column.headerToolTip = locked ? title + "（只读）" : title + (direction?.title ?? "")
            let image = direction.map {
                $0 == .asc ? FileHeaderCell.ascendingIndicator : FileHeaderCell.descendingIndicator
            }
            setIndicatorImage(image, in: column)
        }
        source.browser.displayedNameWidth = layout.columns.first?.width
        headerView?.needsDisplay = true
        gridStyleMask = source.theme.gridLines ? [.solidHorizontalGridLineMask, .solidVerticalGridLineMask] : []
    }

    func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        // AppKit first asks with -1 before a destination is known.
        columnIndex > 0 && newColumnIndex != 0
    }

    func outlineView(_ outlineView: NSOutlineView, didClick tableColumn: NSTableColumn) {
        guard let source, source.listing === source.browser.listing, source.columns?.sortable == true,
              source.browser.canSortAndGroupLocally, let field = (tableColumn as? FileColumn)?.field,
              let key = field.key else { return }
        source.browser.sortByColumn(key, defaultDirection: field.trailing ? .desc : .asc)
    }

    func outlineView(_ outlineView: NSOutlineView, sizeToFitWidthOfColumn columnIndex: Int) -> CGFloat {
        guard let source, tableColumns.indices.contains(columnIndex),
              let column = tableColumns[columnIndex] as? FileColumn else { return 0 }
        let field = column.field
        let font = source.theme.measurementFont(metadata: field != .name)
        let headerSpace = field == .name ? (source.columns?.nameInset ?? 0) + 60 : 32
        var width = column.headerCell.cellSize.width + headerSpace

        func measure(_ item: BrowserItem, indent: CGFloat) {
            let label = field.label(item) ?? source.attributeLabel?(item, field) ?? "—"
            var padding: CGFloat = 14
            var face = font
            if field == .name {
                padding += (source.columns?.nameInset ?? 0) + source.metrics.fileIconSize + source.metrics.spacing + indent
                let count = source.tags?.tags(for: item).count ?? 0
                padding += CGFloat(min(3, count)) * 14
                if count > 3 { padding += 24 }
                if !source.formatting.isEmpty {
                    let style = source.formatting.style(for: item, in: source.browser, tags: source.tags, git: source.git)
                    switch style.face {
                    case .bold: face = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                    case .italic: face = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                    case .monospaced: face = .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
                    case nil: break
                    }
                    if style.badge != nil { padding += 20 }
                }
            } else if field == .folder || field == .origin { padding += source.metrics.fileIconSize + 6 }
            width = max(width, (label as NSString).size(withAttributes: [.font: face]).width + padding)
        }

        // Never enumerate the virtual row count or ask the viewport to page in data.
        if let groups = source.groups {
            for case let .item(item, _, depth) in groups {
                measure(item, indent: CGFloat(depth) * 14)
                if width >= column.maxWidth { break }
            }
        } else {
            let loaded = source.outline?.items ?? (source.listing.version == nil ? source.items : source.listing.snapshot?.items ?? [])
            for item in loaded {
                measure(item, indent: CGFloat(source.outline?[item.id]?.depth ?? 0) * 15)
                if width >= column.maxWidth { break }
            }
        }
        return min(column.maxWidth, max(column.minWidth, ceil(width)))
    }
}
#endif
