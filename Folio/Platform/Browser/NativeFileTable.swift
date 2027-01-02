#if os(macOS)
import SwiftUI
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// AppKit owns row selection, hit testing and drag tracking. Reusable cells host SwiftUI content.
struct NativeFileTable: NSViewRepresentable {
    static let horizontalInset = FolioVisualStyle.Spacing.large + FolioVisualStyle.Spacing.medium

    static func leadingInset(outlineEnabled: Bool) -> CGFloat {
        // Fit the disclosure control in the row's left margin so the file
        // icon starts under the Name header.
        horizontalInset - (outlineEnabled ? FileDisclosure.width + FolioVisualStyle.Spacing.small : 0)
    }

    let browser: BrowserState
    let viewport: BrowserViewport
    let listing: DirectoryListing
    let items: [BrowserItem]
    let groups: [GroupedBrowserRow]?
    // Keep the displayed projection together with its count. A branch can
    // finish loading before AppKit has applied the next table update.
    let outline: BrowserOutlineState.Rows?
    let label: String
    let metrics: FolioRowMetrics
    var copyRows: [CopyTarget] = []
    var columns: FileTableLayout?
    var columnError: ((String) -> Void)?
    var detail: ((BrowserItem, FileTableColumn.Field) -> AnyView)?
    var attributeLabel: ((BrowserItem, FileTableColumn.Field) -> String?)?
    var focusWidth: CGFloat = 0
    let content: (Int) -> AnyView

    @Environment(SidebarGitBadges.self) var git
    @Environment(TagSession.self) var tags: TagSession?
    @Environment(CollectionNavigator.self) var navigator: CollectionNavigator?
    @Environment(\.rowFormatting) var formatting
    @Environment(\.folioTheme) var theme

    var usesPlainMetadata: Bool {
        formatting.isEmpty && theme.usesStandardMetadataFont
    }

    var instanceID: String { tags?.instanceID ?? "local" }

    var fileCount: Int { groups?.count ?? outline?.count ?? listing.total ?? items.count }
    var count: Int { fileCount + copyRows.count }

    func copyTarget(at row: Int) -> CopyTarget? {
        copyRows.indices.contains(row) ? copyRows[row] : nil
    }

    func filePosition(at row: Int) -> Int { row - copyRows.count }

    static func sameGroupRows(_ old: [GroupedBrowserRow]?, _ new: [GroupedBrowserRow]?) -> Bool {
        switch (old, new) {
        case (nil, nil): true
        case let (old?, new?): old.count == new.count && old.elementsEqual(new) { $0.id == $1.id }
        default: false
        }
    }

    func item(at row: Int) -> BrowserItem? {
        let row = filePosition(at: row)
        guard row >= 0, row < fileCount else { return nil }
        if let groups {
            guard case .item(let item, _, _) = groups[row] else { return nil }
            return item
        }
        if let outline { return outline.byPosition[row]?.item }
        return listing.version == nil ? items[row] : listing[row]
    }

    enum PointerHit {
        case background
        case item(BrowserItem)

        var item: BrowserItem? {
            if case let .item(item) = self { return item }
            return nil
        }
    }

    func pointerHit(at row: Int) -> PointerHit? {
        // A header or an unloaded row has no file action. Only space
        // outside the rows can use the background commands.
        guard row >= 0 else { return .background }
        return item(at: row).map(PointerHit.item)
    }

    func index(of key: BrowserFileList.Row) -> Int? {
        fileIndex(of: key).map { $0 + copyRows.count }
    }

    private func fileIndex(of key: BrowserFileList.Row) -> Int? {
        switch key {
        case .position(let row): return row
        case .resource(let id):
            if let groups { return groups.firstIndex { $0.id == .item(id) } }
            if let outline { return outline.positions[id] }
            if listing.version != nil { return listing.index(of: id) }
            return items.firstIndex { $0.id == id }
        }
    }

    /// Only animate a single newly visible branch. Page arrivals, directory
    /// refreshes and tab switches must not look like disclosure clicks.
    func insertedBranch(over smaller: Self) -> Range<Int>? {
        guard copyRows.isEmpty, smaller.copyRows.isEmpty,
              browser === smaller.browser, listing === smaller.listing, let outline,
              count > smaller.count, browser.outlineProgress == nil else { return nil }
        for (id, range) in outline.descendants where range.count == count - smaller.count {
            if smaller.outline?.descendants[id] == nil, smaller.item(at: range.lowerBound - 1)?.id == id {
                return range
            }
        }
        return nil
    }

    var selection: IndexSet {
        if browser.selectionMode.separatesFocus {
            let row = outline != nil || listing.version == nil
                ? browser.focusedID.flatMap { index(of: .resource($0)) }
                : browser.focusedRow.map { $0 + copyRows.count }
            return row.map { IndexSet(integer: $0) } ?? []
        }
        if outline != nil || listing.version != nil {
            return IndexSet(browser.selectedPositions.map { $0 + copyRows.count })
        }
        let ids = browser.selectedIDs
        guard !ids.isEmpty else { return [] }
        return IndexSet((copyRows.count..<count).filter { row in item(at: row).map { ids.contains($0.id) } == true })
    }

    func select(_ rows: IndexSet) {
        guard !viewport.selectingAll, browser.listing === listing,
              rows.first.map({ $0 >= copyRows.count }) ?? true else { return }
        if browser.selectionMode.separatesFocus {
            browser.focusRow(rows.first.flatMap { item(at: $0)?.id })
            return
        }
        if browser.resultSelection != nil, viewport.togglingSelection {
            let positions = Set(rows.map { filePosition(at: $0) })
            let changed = browser.selectedPositions.symmetricDifference(positions)
            guard changed.count == 1, let row = changed.first else { return }
            browser.updateResult(changed, selected: positions.contains(row), focus: item(at: row + copyRows.count)?.id)
            return
        }
        let ids = rows.compactMap { item(at: $0)?.id ?? browser.selectedRows[filePosition(at: $0)]?.id }
        if ids.count == rows.count { browser.select(Set(ids)) }
    }

    func hitsSelectionControl(at point: NSPoint) -> Bool {
        browser.selectionMode.separatesFocus
            && point.x < Self.leadingInset(outlineEnabled: browser.outlineEnabled) + BrowserListLayout.selectionControlWidth
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = FileScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = columns != nil
        scroll.autohidesScrollers = true
        let table = BrowserOutline()
        table.configure(multiple: columns != nil)
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? BrowserOutline else { return }
        table.update(self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let table = scroll.documentView as? BrowserOutline else { return }
        table.source?.viewport.detach(owner: table)
        table.delegate = nil
        table.dataSource = nil
        table.source = nil
    }
}

private final class FileScrollView: NSScrollView {
    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        // Programmatic Shift-wheel scrolling can move just the document clip.
        // Keep the header in the same coordinates as the native columns.
        guard clip === contentView, let table = documentView as? BrowserOutline,
              let header = table.headerView?.superview as? NSClipView,
              header.bounds.minX != clip.bounds.minX else { return }
        header.scroll(to: NSPoint(x: clip.bounds.minX, y: header.bounds.minY))
    }
}

extension NSTableView {
    // Converting a header hit to document coordinates can return a real
    // (scrolled-off) file. Only the clip view can own file interactions.
    func containsFilePoint(_ location: NSPoint) -> Bool {
        guard let scroll = enclosingScrollView else { return false }
        if let headerView, headerView.bounds.contains(headerView.convert(location, from: nil)) { return false }
        let clip = scroll.contentView
        guard clip.bounds.contains(clip.convert(location, from: nil)) else { return false }
        for case let scroller? in [scroll.verticalScroller, scroll.horizontalScroller]
            where !scroller.isHidden && scroller.alphaValue > 0 {
            if scroller.bounds.contains(scroller.convert(location, from: nil)) { return false }
        }
        return true
    }
}

private final class FileCell: NSTableCellView {
    let host: NSHostingView<AnyView>

    init(_ content: AnyView) {
        host = NSHostingView(rootView: content)
        super.init(frame: .zero)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        clipsToBounds = true
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }
}

/// Ordinary text cells do not need a separate SwiftUI graph for every
/// column. Formatted values and attribute editors still use the observed host.
private final class FileTextCell: NSTableCellView {
    private let label = NSTextFieldCell(textCell: "")
    private var points: CGFloat = 0

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { nil }

    func display(_ value: String, field: FileTableColumn.Field, metrics: FolioRowMetrics) {
        let size = max(10, (metrics.listFontSize ?? 13) - 1)
        if points != size {
            points = size
            label.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        }
        label.alignment = field.trailing ? .right : .left
        label.stringValue = value
        toolTip = value.isEmpty ? nil : value
        setAccessibilityValue(value)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let height = min(bounds.height, ceil(points * 1.4))
        let rect = NSRect(x: 4, y: floor((bounds.height - height) / 2),
                          width: max(0, bounds.width - 8), height: height)
        label.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        label.drawInterior(withFrame: rect, in: self)
    }

    override func accessibilityFrame() -> NSRect {
        super.accessibilityFrame().insetBy(dx: 5, dy: 0)
    }
}

final class BrowserOutline: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSGestureRecognizerDelegate {
    var hasColumnOverflow: Bool {
        guard source?.columns != nil, let clip = enclosingScrollView?.contentView else { return false }
        return bounds.width > clip.bounds.width + 0.5
    }

    fileprivate(set) var source: NativeFileTable?
    private var applying = false
    // Native identifiers must survive insertion above an existing row.
    // Keep the implicit position mapping for large virtual results.
    private var rowIDs: [Int] = []
    private var nextID = 0
    private static let animatedRowLimit = 4096
    private static let cell = NSUserInterfaceItemIdentifier("file")
    var menuRows: FileMenuRows? {
        didSet {
            guard let source, menuRows != nil || oldValue != nil else { return }
            enumerateAvailableRowViews { row, index in
                (row as? FileMenuRowView)?.segment = self.menuRows?.segment(at: index, in: source)
            }
        }
    }

    private func configureSingleColumn() {
        let column = NSTableColumn(identifier: Self.cell)
        column.resizingMask = .autoresizingMask
        column.minWidth = 1
        addTableColumn(column)
        outlineTableColumn = column
        headerView = nil
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        enclosingScrollView?.hasHorizontalScroller = false
        gridStyleMask = []
    }

    func configure(multiple: Bool = false) {
        style = .plain
        indentationPerLevel = 0
        indentationMarkerFollowsCell = false
        if !multiple { configureSingleColumn() }
        autoresizingMask = [.width]
        allowsEmptySelection = true
        allowsTypeSelect = false
        verticalMotionCanBeginDrag = true
        setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        setDraggingSourceOperationMask([], forLocal: false)
        configureSecondaryButton()
        let click = NSClickGestureRecognizer(target: self, action: #selector(openDirectoryTab(_:)))
        click.delegate = self
        click.delaysPrimaryMouseButtonEvents = true
        addGestureRecognizer(click)
        target = self
        action = #selector(clickRow)
        doubleAction = #selector(openClickedRow)
        delegate = self
        dataSource = self
        #if DEBUG
        ScrollFrameProbe.active?.work.probes += 1
        #endif
    }

    func update(_ next: NativeFileTable) {
        applying = true
        defer { applying = false }
        if source?.viewport !== next.viewport { source?.viewport.detach(owner: self) }
        let previous = source
        let oldCount = previous?.count ?? 0
        let switching = previous != nil && previous?.browser !== next.browser
        if switching || previous?.listing.location != next.listing.location ||
            previous?.copyRows.map(\.url) != next.copyRows.map(\.url) {
            cancelSingleClick()
            contextClick = nil
        }
        let projecting = previous?.listing === next.listing && (previous?.outline != nil || next.outline != nil)
        let delta = abs(oldCount - next.count)
        let reuse = previous?.groups == nil && next.groups == nil
            && ((switching && delta <= 512) || (projecting && delta <= Self.animatedRowLimit))
        let reload = (!reuse && (previous?.listing !== next.listing || oldCount != next.count))
            || previous?.copyRows.count != next.copyRows.count
            || (previous?.fileCount != next.fileCount && (previous?.copyRows.isEmpty == false || !next.copyRows.isEmpty))
            || !NativeFileTable.sameGroupRows(previous?.groups, next.groups)
            || previous?.columns?.columns.map(\.field) != next.columns?.columns.map(\.field)
            || previous?.usesPlainMetadata != next.usesPlainMetadata
            || previous?.metrics != next.metrics
            || (!rowIDs.isEmpty && next.count > Self.animatedRowLimit)
        source = next
        if previous?.listing !== next.listing, next.listing.version != nil {
            observePages(next.listing)
        }
        if next.columns != nil {
            applyColumns(next)
        } else if previous?.columns != nil {
            for column in tableColumns { removeTableColumn(column) }
            configureSingleColumn()
        }
        if switching || previous?.listing.location != next.listing.location ||
            (previous?.columns != nil && next.columns == nil) {
            scroll(NSPoint(x: 0, y: visibleRect.minY))
        }
        setAccessibilityLabel(next.label)
        allowsMultipleSelection = !next.browser.selectionMode.separatesFocus
        usesAlternatingRowBackgroundColors = next.theme.alternatingRows
        if reload {
            rowHeight = next.metrics.rowHeight
            intercellSpacing = .zero
            rowIDs = []
            reloadData()
        } else {
            if let previous, oldCount != next.count {
                resize(from: previous, to: next)
            }
            enumerateAvailableRowViews { row, index in
                guard index >= 0, index < next.count else { return }
                (row as? FileMenuRowView)?.segment = self.menuRows?.segment(at: index, in: next)
                (row as? FileMenuRowView)?.focusWidth = next.focusWidth
                for column in 0..<min(row.numberOfColumns, self.numberOfColumns) {
                    let field = (self.tableColumns[column] as? FileColumn)?.field ?? .name
                    if let cell = row.view(atColumn: column) as? FileCell {
                        cell.host.rootView = self.root(at: index, field: field)
                    } else if let cell = row.view(atColumn: column) as? FileTextCell {
                        self.updateText(cell, field: field, index: index)
                    }
                }
            }
        }
        let selection = next.selection
        if selectedRowIndexes != selection {
            selectRowIndexes(selection, byExtendingSelection: false)
        }
        if window != nil {
            next.viewport.attach(self, browser: next.browser, owner: self)
            if switching, next.browser.scrollAnchor == nil || !next.browser.filterQuery.isEmpty {
                next.viewport.scroll(to: .position(0), anchor: .top)
            }
        }
    }

    private func resize(from old: NativeFileTable, to next: NativeFileTable) {
        let inserting = next.count > old.count
        let larger = inserting ? next : old
        let smaller = inserting ? old : next
        let bottom = Int(ceil(visibleRect.maxY / rowHeight))
        guard !next.theme.reduceMotion, larger.count <= Self.animatedRowLimit,
              let branch = larger.insertedBranch(over: smaller), branch.lowerBound < bottom else {
            resize(smaller.count..<larger.count, inserting: inserting, animated: false)
            return
        }

        // AppKit skips large insertions and can move the following row thousands
        // of points on collapse. Resize offscreen slots first, then slide only
        // the rows that fit below the parent into the visible table.
        let visible = branch.lowerBound..<min(branch.upperBound, bottom)
        let excess = branch.count - visible.count
        if excess > 0 {
            let tail = inserting ? old.count : old.count - excess
            resize(tail..<(tail + excess), inserting: inserting, animated: false)
        }
        if rowIDs.isEmpty {
            rowIDs = Array(0..<numberOfRows)
            nextID = numberOfRows
        }
        resize(visible, inserting: inserting, animated: true)
    }

    private func resize(_ range: Range<Int>, inserting: Bool, animated: Bool) {
        if !rowIDs.isEmpty {
            if inserting {
                rowIDs.insert(contentsOf: nextID..<(nextID + range.count), at: range.lowerBound)
                nextID += range.count
            } else {
                rowIDs.removeSubrange(range)
            }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? FileDisclosure.duration : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let indexes = IndexSet(integersIn: range)
            if inserting {
                insertItems(at: indexes, inParent: nil, withAnimation: animated ? .slideDown : [])
            } else {
                removeItems(at: indexes, inParent: nil, withAnimation: animated ? .slideUp : [])
            }
        }
    }

    private func position(of item: Any) -> Int? {
        guard !rowIDs.isEmpty else { return item as? Int }
        let index = row(forItem: item)
        return index >= 0 ? index : nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelSingleClick()
        guard let source else { return }
        if window == nil {
            source.viewport.detach(owner: self)
            contextClick = nil
        } else {
            source.viewport.attach(self, browser: source.browser, owner: self)
        }
    }

    // Display the model's depth-first projection as one native table. Stable
    // positions avoid loading a file or allocating a node for each row.
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? source?.count ?? 0 : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        NSNumber(value: rowIDs.isEmpty ? index : rowIDs[index])
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    private struct Detail: View {
        let source: NativeFileTable
        let index: Int
        let field: FileTableColumn.Field

        var body: some View {
            // Keep page lookup inside SwiftUI's block-level observation scope.
            if let item = source.item(at: index) {
                source.detail?(item, field)
                    .frame(maxWidth: .infinity, alignment: field.trailing ? .trailing : .leading)
            }
        }
    }

    private func root(at index: Int, field: FileTableColumn.Field) -> AnyView {
        guard let source, index >= 0, index < source.count else { return AnyView(EmptyView()) }
        let name = field == .name
        let cell: AnyView
        if let target = source.copyTarget(at: index) {
            cell = AnyView(CopyPlaceholderCell(target: target, field: field, browser: source.browser,
                                               metrics: source.metrics))
        } else {
            cell = name ? source.content(source.filePosition(at: index)) : AnyView(Detail(source: source, index: index, field: field))
        }
        return AnyView(cell
            .padding(.leading, name ? NativeFileTable.leadingInset(outlineEnabled: source.browser.outlineEnabled) : 6)
            .padding(.trailing, source.columns == nil ? NativeFileTable.horizontalInset : 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .environment(source.git)
            .environment(source.tags)
            .environment(source.navigator)
            .environment(\.rowFormatting, source.formatting)
            .environment(\.folioTheme, source.theme)
            .environment(\.folioRowMetrics, source.metrics))
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        guard let source, let index = position(of: item) else { return nil }
        let row = makeView(withIdentifier: FileMenuRowView.reuseID, owner: self) as? FileMenuRowView
            ?? FileMenuRowView()
        row.identifier = FileMenuRowView.reuseID
        row.focusWidth = source.focusWidth
        row.segment = menuRows?.segment(at: index, in: source)
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        guard let source, let groups = source.groups, let index = position(of: item) else { return false }
        let row = source.filePosition(at: index)
        guard groups.indices.contains(row),
              case .header = groups[row] else { return false }
        return true
    }

    // One observation per result, independent of the number of rows and
    // columns. An arrival or eviction updates visible text cells and syncs
    // virtual or focus-separated selection indices without rebuilding the view.
    private func observePages(_ listing: DirectoryListing) {
        let id = ObjectIdentifier(listing)
        let blocks = listing.residentBlocks
        withObservationTracking {
            _ = listing.snapshot
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, let source = self.source, ObjectIdentifier(source.listing) == id else { return }
                let listing = source.listing
                self.observePages(listing)
                let changed = blocks.symmetricDifference(listing.residentBlocks)
                self.enumerateAvailableRowViews { row, index in
                    guard let source = self.source else { return }
                    let position = source.filePosition(at: index)
                    guard position >= 0, changed.contains(DirectoryWindow.start(position)) else { return }
                    for column in 0..<min(row.numberOfColumns, self.numberOfColumns) {
                        guard let cell = row.view(atColumn: column) as? FileTextCell,
                              let field = (self.tableColumns[column] as? FileColumn)?.field else { continue }
                        self.updateText(cell, field: field, index: index)
                    }
                }
                if source.browser.resultSelection != nil || source.browser.selectionMode.separatesFocus {
                    let selection = source.selection
                    if self.selectedRowIndexes != selection {
                        let previousApplying = self.applying
                        self.applying = true
                        defer { self.applying = previousApplying }
                        self.selectRowIndexes(selection, byExtendingSelection: false)
                    }
                }
            }
        }
    }

    private func updateText(_ cell: FileTextCell, field: FileTableColumn.Field, index: Int) {
        guard let source else { return }
        let paged = source.listing.version != nil && source.outline == nil && source.groups == nil
        let item = paged ? source.listing.residentItem(at: source.filePosition(at: index)) : source.item(at: index)
        cell.display(item.flatMap(field.label) ?? "", field: field, metrics: source.metrics)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let index = position(of: item), let source else { return nil }
        let field = (tableColumn as? FileColumn)?.field ?? .name
        if case let .file(id) = field, FileListColumn(id).attributeID == nil,
           source.usesPlainMetadata, source.copyTarget(at: index) == nil {
            let identifier = NSUserInterfaceItemIdentifier("metadata")
            let cell = makeView(withIdentifier: identifier, owner: self) as? FileTextCell ?? FileTextCell()
            cell.identifier = identifier
            updateText(cell, field: field, index: index)
            return cell
        }
        let identifier = tableColumn?.identifier ?? Self.cell
        let content = root(at: index, field: field)
        if let cell = makeView(withIdentifier: identifier, owner: self) as? FileCell {
            cell.host.rootView = content
            return cell
        }
        let cell = FileCell(content)
        cell.identifier = identifier
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if self.outlineView(outlineView, isGroupItem: item) { return max(26, rowHeight) }
        return rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let index = position(of: item) else { return false }
        return source?.item(at: index) != nil
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !applying else { return }
        source?.select(selectedRowIndexes)
    }

    override func keyDown(with event: NSEvent) {
        let key = Int(event.keyCode)
        // The window's shortcut monitor handles custom bindings before the list receives the event.
        if event.shortcut == KeyboardShortcut(.return, modifiers: []), !event.modifierFlags.contains(.function),
           let window, window.firstResponder === self, window.attachedSheet == nil, !window.isSheet,
           !ShortcutInput.protectsInput(in: window),
           let source, source.browser.listing === source.listing {
            let browser = source.browser
            let context = CommandContext(browser: browser.archiveOwner ?? browser)
            // A whole-result selection has no explicit row to pass to the Open command.
            if !event.isARepeat, context.displayedList === browser, browser.filterError == nil,
               browser.selectionMode.separatesFocus || browser.selectedIDs.count == 1 {
                BrowserCommand.open.perform(in: context)
            }
            return
        }
        guard key == kVK_RightArrow || key == kVK_LeftArrow,
              let source, source.browser.listing === source.listing, source.browser.outlineEnabled,
              window?.firstResponder === self, !BrowserFilterInput.isComposing(in: self),
              event.modifierFlags.intersection([.command, .control, .shift]).isEmpty,
              let item = source.browser.focusedItem else {
            super.keyDown(with: event)
            return
        }
        let browser = source.browser
        let recursive = event.modifierFlags.contains(.option)
        if key == kVK_RightArrow {
            if browser.canExpand(item), !browser.isExpanded(item) || recursive {
                browser.setExpanded(true, item: item, recursive: recursive)
            }
        } else if browser.isExpanded(item) || browser.isExpanding(item) || (recursive && browser.canExpand(item)) {
            browser.setExpanded(false, item: item, recursive: recursive)
        } else if !recursive, let parent = browser.outlineParent(of: item.id) {
            browser.focusRow(parent.id)
            source.viewport.scroll(to: .resource(parent.id), anchor: nil)
        }
    }

    // AppKit also sends the table action at the end of a rubber-band
    // selection. Only collapse a selection that already included the click.
    private var selectedClickRow: Int?
    private var tabDirectory: BrowserItem?
    private weak var tabLayout: PaneLayout?

    func cancelSingleClick() {
        selectedClickRow = nil
        tabDirectory = nil
        tabLayout = nil
    }

    func prepareSingleClick(at row: Int, tabLayout: PaneLayout?) {
        selectedClickRow = row >= 0 && isRowSelected(row) ? row : nil
        guard let tabLayout, let item = source?.item(at: row), item.kind == .directory else { return }
        self.tabLayout = tabLayout
        tabDirectory = item
    }

    // Delay only a modified directory press. If the pointer starts dragging,
    // AppKit receives the original press and retains its native drag behavior.
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 1, event.modifierFlags.opensDirectoryTab,
              let source, source.listing === source.browser.listing,
              tabDirectory != nil, tabLayout?.pane(showing: source.browser) != nil else { return false }
        let markEnd = NativeFileTable.leadingInset(outlineEnabled: source.browser.outlineEnabled)
            + BrowserListLayout.selectionColumnWidth
        return !source.browser.selectionMode.separatesFocus || convert(event.locationInWindow, from: nil).x >= markEnd
    }

    @objc private func openDirectoryTab(_ gesture: NSClickGestureRecognizer) {
        defer { cancelSingleClick() }
        guard let source, source.listing === source.browser.listing,
              let tabDirectory, let hit = source.item(at: row(at: gesture.location(in: self))),
              hit.id == tabDirectory.id, hit.resource == tabDirectory.resource else { return }
        tabLayout?.openDirectoryTab(item: tabDirectory, in: source.browser)
    }

    @objc private func clickRow() {
        defer { selectedClickRow = nil }
        guard let source, source.browser.selectionMode == .standard,
              let event = NSApp.currentEvent, event.type == .leftMouseUp,
              event.modifierFlags.intersection([.command, .shift, .control]).isEmpty,
              clickedRow == selectedClickRow, numberOfSelectedRows > 1, isRowSelected(clickedRow) else { return }
        selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
    }

    @objc private func openClickedRow() {
        guard let source, let item = source.item(at: clickedRow) else { return }
        let event = NSApp.currentEvent
        if let event, source.hitsSelectionControl(at: convert(event.locationInWindow, from: nil)) { return }
        let flags = event?.modifierFlags ?? []
        BrowserOpen.shared.activate(item, in: source.browser, from: source.listing.location,
                                    preservingSelection: !flags.intersection([.command, .shift]).isEmpty)
    }

    private(set) var fileDrag: FileDrag?
    private(set) var archiveDrag: ArchiveDrag?
    private var dragSequence: Int?
    private var writers: [BrowserItem.ID: NSPasteboardWriting] = [:]
    private var contextClick: (NSEvent, ContextMenuTarget)?

    // AppKit calls this once for each row after deciding a drag should begin.
    // Validate the complete selection once, including checked, offscreen files.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let source, source.browser.listing === source.listing,
              let row = position(of: item), let file = source.item(at: row) else { return nil }
        let browser = source.browser
        // A cancelled drag may still be animating back when AppKit asks
        // for the next batch. Never reuse the preceding session's writers.
        if dragSequence != nil { clearDrag() }
        if browser.isArchiveListing {
            if archiveDrag == nil {
                guard let batch = ArchiveDrag(list: browser, hit: file) else { return nil }
                archiveDrag = batch
                writers = batch.providers
                setDraggingSourceOperationMask(.copy, forLocal: true)
                setDraggingSourceOperationMask(.copy, forLocal: false)
            }
            return writers[file.id]
        }
        if !browser.isLive {
            let entry = NSPasteboardItem()
            let ref = TagSession.itemRef(for: file, instanceID: source.instanceID)
            let payload = TagDragPayload(instanceID: source.instanceID, items: [ref])
            if let data = try? JSONEncoder().encode(payload) {
                entry.setData(data, forType: .init(UTType.folioTagDrag.identifier))
            }
            return entry
        }
        if fileDrag == nil {
            guard browser.resultSelection == nil, CommandContext(browser: browser).acceptsCommands else { return nil }
            let selected = browser.selectedIDs.contains(file.id)
            let files = selected ? browser.selectedItems : [file]
            guard !selected || files.count == browser.selectedIDs.count,
                  let batch = FileDrag(browser: browser, items: files, right: false) else { return nil }
            fileDrag = batch
            writers = Dictionary(uniqueKeysWithValues: zip(batch.shelfSelection.items.map(\.id), batch.entries))
            setDraggingSourceOperationMask(batch.externalMask, forLocal: false)
        }
        return writers[file.id]
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        cancelSingleClick()
        dragSequence = session.draggingSequenceNumber
        let dragRows = IndexSet(draggedItems.compactMap { position(of: $0) })
        // Only the focus row belongs to AppKit's selection in checkbox and
        // professional modes. Publish the complete validated batch together.
        if writers.count > dragRows.count {
            let included = Set(dragRows.compactMap { source?.item(at: $0)?.id })
            let ids = archiveDrag?.members.map(\.id.objectID) ?? fileDrag?.shelfSelection.items.map(\.id) ?? []
            let additional = ids.compactMap { included.contains($0) ? nil : writers[$0] }
            guard session.draggingPasteboard.writeObjects(additional) else {
                // A partial batch must not leave the focused item draggable.
                session.draggingPasteboard.clearContents()
                clearDrag()
                return
            }
        }
        // AppKit can start a drag before committing a click on an unselected
        // row. Keep that row selected even if the drag ends over itself.
        if source?.browser.selectionMode == .standard, dragRows.count == 1,
           selectedRowIndexes.isDisjoint(with: dragRows) {
            selectRowIndexes(dragRows, byExtendingSelection: false)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        SpringNavigation.shared.end(session.draggingSequenceNumber)
        if dragSequence == session.draggingSequenceNumber { clearDrag() }
    }

    private func clearDrag() {
        dragSequence = nil
        fileDrag = nil
        archiveDrag = nil
        setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        writers.removeAll()
        setDraggingSourceOperationMask([], forLocal: false)
    }

    func prepareSecondaryDrag(_ event: NSEvent, target: ContextMenuTarget) -> Bool {
        guard event.type == .rightMouseDown, event.modifierFlags.contains(.command),
              target.context.browser.isLive, target.isCurrent else { return false }
        contextClick = (event, target)
        return true
    }

    // Command-right-click can start a drag or open the menu on release.
    private func configureSecondaryButton() {
        let click = NSClickGestureRecognizer(target: self, action: #selector(showMenu))
        let pan = NSPanGestureRecognizer(target: self, action: #selector(secondaryDrag(_:)))
        click.buttonMask = 2
        pan.buttonMask = 2
        addGestureRecognizer(click)
        addGestureRecognizer(pan)
    }

    @objc private func showMenu() {
        guard let (event, target) = contextClick else { return }
        contextClick = nil
        source?.viewport.dragSource?.showMenu(event, target: target)
    }

    @objc private func secondaryDrag(_ sender: NSPanGestureRecognizer) {
        guard sender.state == .began, let (event, target) = contextClick else { return }
        contextClick = nil
        guard target.isCurrent else { return }
        source?.viewport.dragSource?.beginSecondaryDrag(event, items: target.items)
    }
}
#endif
