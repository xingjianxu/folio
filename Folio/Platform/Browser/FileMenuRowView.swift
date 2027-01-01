#if os(macOS)
import AppKit

/// Resolve the menu's snapshot against the displayed rows, including expanded
/// children. A group header or a missing page always breaks a range.
@MainActor
struct FileMenuRows {
    private let listing: DirectoryListing
    private let ids: Set<BrowserItem.ID>
    private let result: BrowserResultSelection?
    private let selected: Bool
    private let reservesDisclosure: Bool

    init?(_ target: ContextMenuTarget) {
        guard !target.items.isEmpty || target.result != nil else { return nil }
        let browser = target.context.browser
        listing = browser.listing
        ids = Set(target.items.map(\.id))
        result = target.result
        selected = result != nil || !ids.isDisjoint(with: browser.selectedIDs)
        // Use one margin across mixed selections so adjoining edges line up.
        // Paged selections may include folders outside the loaded window.
        reservesDisclosure = browser.outlineEnabled && (result != nil || target.items.contains { $0.kind == .directory })
    }

    nonisolated static func borderWidth(selected: Bool) -> CGFloat { selected ? 1 : 2 }

    struct Segment: Equatable {
        let starts: Bool
        let ends: Bool
        let selected: Bool
        let separatesFocus: Bool
        let horizontalInset: CGFloat

        var borderWidth: CGFloat { FileMenuRows.borderWidth(selected: selected) }
    }

    func segment(at row: Int, in table: NativeFileTable) -> Segment? {
        guard table.listing === listing, table.browser.listing === listing else { return nil }
        func includes(_ index: Int) -> Bool {
            guard let item = table.item(at: index) else { return false }
            // Whole-result selections use absolute positions in a paged
            // listing, which cannot also be grouped or expanded.
            if let result { return !result.excluded.contains(table.filePosition(at: index)) }
            return ids.contains(item.id)
        }
        guard includes(row) else { return nil }
        let separatesFocus = table.browser.selectionMode.separatesFocus
        return Segment(starts: !includes(row - 1), ends: !includes(row + 1),
                       selected: selected, separatesFocus: separatesFocus,
                       horizontalInset: separatesFocus ? 0 : (reservesDisclosure ? 4 : 10))
    }
}

final class FileMenuRowView: NSTableRowView {
    static let reuseID = NSUserInterfaceItemIdentifier("fileRow")
    var focusWidth: CGFloat = 0 {
        didSet { if focusWidth != oldValue { needsDisplay = true } }
    }
    var segment: FileMenuRows.Segment? {
        didSet { if segment != oldValue { needsDisplay = true } }
    }

    // Extend joined edges past the row's clip so only the ends are rounded.
    private func path(_ segment: FileMenuRows.Segment, inset: CGFloat, fill: Bool = false) -> NSBezierPath {
        let radius: CGFloat = 8
        // In checkbox/professional mode the native fill belongs only to the
        // focused row. Leave the leading mark inside the shared outline.
        let focusOnly = fill && segment.separatesFocus
        let top = segment.starts || focusOnly ? inset : -radius
        let bottom = segment.ends || focusOnly ? inset : -radius
        var rect = bounds.insetBy(dx: segment.horizontalInset + inset, dy: 0)
        rect.origin.y += isFlipped ? top : bottom
        rect.size.height -= top + bottom
        return NSBezierPath(roundedRect: rect, xRadius: radius - inset, yRadius: radius - inset)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard let segment else { return }
        let width = segment.borderWidth
        let border = path(segment, inset: width / 2)
        if isSelected {
            NSColor.controlBackgroundColor.setFill()
            border.fill()
        }
        NSColor.selectedContentBackgroundColor.setStroke()
        border.lineWidth = width
        border.stroke()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard let segment else {
            super.drawSelection(in: dirtyRect)
            if focusWidth > 0 {
                NSColor.labelColor.setStroke()
                let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: focusWidth / 2),
                                          xRadius: 4, yRadius: 4)
                border.lineWidth = focusWidth
                border.stroke()
            }
            return
        }
        // Keep AppKit's selection color, emphasis and text contrast.
        NSGraphicsContext.saveGraphicsState()
        path(segment, inset: segment.borderWidth + 2, fill: true).addClip()
        super.drawSelection(in: dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }
}
#endif
