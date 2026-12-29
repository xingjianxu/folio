import SwiftUI

/// A presentation of a live attribute snapshot. Keep row identity independent
/// of display names, sort order and missing field values.
struct BrowserAttributeColumn: Identifiable {
    let id: String
    let title: String
    let width: CGFloat
    let values: [BrowserItem.ID: String]
}

struct BrowserFileList: View {
    let browser: BrowserState
    let items: [BrowserItem]
    var attributes: AttributeSession?
    var attributeSelection: LiveInspectorAttributes.Selection?

    @Environment(\.folioTheme) private var theme
    @Environment(\.folioRowMetrics) private var metrics
    @Environment(\.showsMultipleBrowserPanes) private var showsMultipleBrowserPanes
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @Environment(TagSession.self) private var tags: TagSession?
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var hasFocus: Bool
    @State private var horizontalOffset: CGFloat = 0

    private var isSource: Bool { layout == nil || layout?.activePane.browser === browser }

    private var inColumns: Bool { browser.viewKind == .columns && browser.viewSource != nil }

    private var listLabel: String {
        if isSource { return "源面板文件列表" }
        return layout?.targetPane?.browser === browser ? "目标面板文件列表" : "文件列表"
    }

    #if os(macOS)
    @State private var input: BrowserFilterInput?
    @State private var quickLook: LocalPreview?
    #endif
    @State private var groupDate = Date.now
    @State private var composition = ""
    @State private var preview: SamplePreview?
    #if os(macOS)
    @State private var viewport = BrowserViewport()
    @State private var hover = HoverPreviewSession()
    #else
    @State private var presentedRows: Set<Int> = []
    #endif

    var body: some View {
        let boundaries = FolioVisualStyle.Boundaries(contrast: contrast, reduceTransparency: theme.bar == .opaque)
        #if os(macOS)
        // Match the native cell padding, including the leading selection mark.
        let headerInset = NativeFileTable.horizontalInset
        #else
        let headerInset = FolioVisualStyle.Spacing.large
        #endif
        GeometryReader { geometry in
            let groupedSnapshot = snapshot
            let plan = listLayout(width: geometry.size.width)
            let grid = BrowserGridLayout(kind: browser.presentedKind,
                                         size: browser.iconSize, width: geometry.size.width)
            VStack(spacing: 0) {
                Group {
                    if let grid {
                        HStack {
                            Text(grid.title).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            if !grid.compact && !grid.gallery && browser.flatOptions == nil {
                                Menu {
                                    ForEach(GridIconSize.allCases, id: \.self) { size in
                                        Button(size.title) { browser.iconSize = size }
                                    }
                                } label: {
                                    Text((browser.iconSize ?? .medium).title)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .accessibilityIdentifier("gridIconSize")
                            }
                            if browser.canReorderManually || browser.hasPinnedItems { manualOrderHeaderMenu }
                            sortGroupPopoverButton
                        }
                        .font(.callout)
                        .lineLimit(1)
                    } else if inColumns {
                        HStack {
                            BrowserColumnTitle(name: browser.listing.name ?? "", active: true)
                            sortGroupPopoverButton
                        }
                    } else {
                        columns(plan, item: nil)
                    }
                }
                .padding(.leading, grid == nil && browser.selectionMode.separatesFocus
                         ? BrowserListLayout.selectionColumnWidth : 0)
                .padding(.horizontal, headerInset)
                .padding(.vertical, FolioVisualStyle.Spacing.small)
                .background(theme.bar.style)
                .accessibilityAddTraits(.isHeader)
                Divider()
                if let groupedSnapshot, !browser.showsRecentFiles {
                    ActiveGroupBar(browser: browser, snapshot: groupedSnapshot)
                    Divider()
                }
                ScrollViewReader { proxy in
                    let scroll: (Row, UnitPoint?) -> Void = { row, anchor in
                        #if os(macOS)
                        if grid == nil {
                            // Returning from a grid creates a new scroll view. Wait
                            // for AppKit to install and size its document view.
                            if anchor == .center {
                                Task { @MainActor [listing = browser.listing] in
                                    await Task.yield()
                                    if browser.listing === listing { viewport.scroll(to: row, anchor: anchor) }
                                }
                            } else {
                                viewport.scroll(to: row, anchor: anchor)
                            }
                            return
                        }
                        #endif
                        proxy.scrollTo(row, anchor: anchor)
                    }
                    Group {
                        if let grid {
                            BrowserFileGrid(browser: browser, items: items, snapshot: groupedSnapshot,
                                            grid: grid, title: highlightedName, hasFocus: $hasFocus)
                                .id(ObjectIdentifier(browser))
                        } else {
                            #if os(macOS)
                            let grouped = groupedSnapshot?.visibleRows(collapsedPaths: browser.collapsedGroupPaths)
                            let rows = Rows(items: items, listing: browser.listing,
                                            outline: browser.outlineActive ? browser.outline.rows : nil)
                            NativeFileTable(browser: browser, viewport: viewport, listing: rows.listing,
                                            items: items, groups: grouped,
                                            outline: rows.outline, label: listLabel,
                                            metrics: metrics) { index in
                                if let grouped, let groupedSnapshot {
                                    return AnyView(groupedRowView(grouped[index], position: index,
                                                                  snapshot: groupedSnapshot, width: geometry.size.width,
                                                                  boundaries: boundaries))
                                }
                                return AnyView(FileRow {
                                    fileRow(.position(index), in: rows, plan: plan, boundaries: boundaries)
                                })
                            }
                            #else
                            if let groupedSnapshot {
                                groupedFileRows(snapshot: groupedSnapshot, width: geometry.size.width, boundaries: boundaries)
                            } else {
                                fileRows(plan: plan, boundaries: boundaries)
                            }
                            #endif
                        }
                    }
                    #if os(macOS)
                    .overlay {
                        if grid == nil, SettingsStore.shared.active[.hoverPreview] == .flag(true) {
                            let groups = groupedSnapshot?.visibleRows(collapsedPaths: browser.collapsedGroupPaths)
                            let listing = browser.listing
                            HoverPreviewOverlay(session: hover, localFiles: browser.localFiles) { row in
                                if let groups {
                                    guard groups.indices.contains(row), case .item(let item, _, _) = groups[row]
                                    else { return nil }
                                    return item
                                }
                                if browser.outlineActive { return browser.item(at: row) }
                                if listing.version != nil { return listing[row] }
                                return items.indices.contains(row) ? items[row] : nil
                            }
                        }
                    }
                    .alternatingRowBackgrounds(theme.alternatingRows && grid == nil ? .enabled : .automatic)
                    #else
                    .listStyle(.plain)
                    #endif
                    #if !os(macOS)
                    .onKeyPress(.return) {
                        guard hasFocus, composition.isEmpty, browser.selectedIDs.count == 1,
                              let location = browser.selectedItems.first?.destination else { return .ignored }
                        browser.navigate(to: location)
                        return .handled
                    }
                    #endif
                    .accessibilityLabel(listLabel)
                    .focused($hasFocus)
                    .task(id: isSource ? browser.listFocusRequest : nil) {
                        guard isSource else { return }
                        // A restored task may be installing both native lists this turn.
                        await Task.yield()
                        if !Task.isCancelled { hasFocus = true }
                    }
                    .environment(\.defaultMinListRowHeight, metrics.rowHeight)
                    .sheet(item: $preview, onDismiss: { hasFocus = true }) { session in
                        SamplePreviewView(preview: session)
                    }
                    .onChange(of: browser.quickLookRequest) { _, id in
                        guard let id else { return }
                        browser.quickLookRequest = nil
                        guard isSource, browser.quickLookTarget == id else { return }
                        #if os(macOS)
                        if browser.isLive {
                            guard quickLook == nil else { return }
                            quickLook = LocalPreview(browser: browser, focus: id == browser.focusedID ? nil : id)
                            return
                        }
                        #endif
                        preview = SamplePreview(browser: browser, focus: id)
                    }
                    .onKeyPress(.space, phases: .down) { press in
                        guard hasFocus, composition.isEmpty else { return .ignored }
                        if press.modifiers.isEmpty {
                            if !browser.filterQuery.isEmpty, browser.filterOptions.acceptsSpaces {
                                browser.updateFilter(browser.filterQuery + " ")
                                return .handled
                            }
                            if browser.selectionMode == .professional {
                                browser.toggleFocusedSelection()
                                return .handled
                            }
                            #if os(macOS)
                            // The configurable preview command is handled by ShortcutInput.
                            return .ignored
                            #endif
                        } else if press.modifiers != .shift || browser.selectionMode != .professional {
                            return .ignored
                        }
                        #if os(macOS)
                        if browser.isLive {
                            quickLook = LocalPreview(browser: browser)
                            return .handled
                        }
                        #endif
                        guard let session = SamplePreview(browser: browser) else { return .ignored }
                        preview = session
                        return .handled
                    }
                    #if os(macOS)
                    .background {
                        // Let the enclosing horizontal scroll view handle column navigation.
                        if !inColumns {
                            BrowserPointerInput(browser: browser) { delta in
                                horizontalOffset = min(max(0, horizontalOffset + delta), plan.overflow)
                            }
                            // The filmstrip owns horizontal scrolling, including Shift-wheel.
                            .padding(.bottom, grid?.gallery == true
                                     ? BrowserGridLayout.stripHeight + 2 * BrowserGridLayout.inset : 0)
                        }
                    }
                    .overlay {
                        FileContextMenu(browser: browser, viewport: viewport) { id in
                            quickLook = LocalPreview(browser: browser, focus: id)
                        }
                    }
                    .modifier(LocalQuickLook(browser: browser, session: $quickLook, isSource: isSource) {
                        hasFocus = true
                    })
                    .onKeyPress { _ in
                        guard browser.flatOptions == nil else { return .ignored }
                        let receiver = input ?? BrowserFilterInput()
                        input = receiver
                        return receiver.handle(in: browser, composition: $composition)
                    }
                    .onChange(of: hasFocus) {
                        if !hasFocus {
                            composition = ""
                            input = nil
                        }
                    }
                    #endif
                    .modifier(BrowserScrollRestoration(browser: browser) { row in
                        scroll(row, .top)
                    })
                    #if !os(macOS)
                    .onChange(of: presentedRows) {
                        guard let first = presentedRows.min(), let last = presentedRows.max() else { return }
                        browser.showRows(first..<(last + 1))
                    }
                    #endif
                    .onChange(of: grid) {
                        if isSource { browser.listFocusRequest = UUID() }
                        guard grid?.masonry != true else { return }
                        let focus = grid?.gallery == true ? browser.focusedID : nil
                        guard let anchor = focus ?? browser.arrangementAnchor else { return }
                        if let row = browser.directory?.window?.index(of: anchor)
                            ?? browser.selectedRows.first(where: { $0.value.id == anchor })?.key {
                            scroll(Row.position(row), .center)
                        } else if grid == nil, groupedSnapshot != nil {
                            #if os(macOS)
                            scroll(.resource(anchor), .center)
                            #else
                            proxy.scrollTo(GroupedBrowserRow.RowID.item(anchor), anchor: .center)
                            #endif
                        } else {
                            scroll(Row.resource(anchor), .center)
                        }
                    }
                    .onChange(of: browser.revealID, initial: true) {
                        guard grid?.masonry != true, let id = browser.revealID else { return }
                        browser.revealID = nil
                        if browser.outlineActive {
                            scroll(.resource(id), nil)
                        } else if let row = browser.directory?.window?.index(of: id)
                            ?? browser.selectedRows.first(where: { $0.value.id == id })?.key {
                            scroll(Row.position(row), nil)
                        } else {
                            scroll(Row.resource(id), nil)
                        }
                        if isSource { hasFocus = true }
                    }
                    .onChange(of: browser.requestID) {
                        guard browser.requestID == nil, browser.directory?.window == nil else { return }
                        if browser.filterQuery.isEmpty, let anchor = browser.scrollAnchor {
                            scroll(Row.resource(anchor), .top)
                        } else if let id = browser.focusedID {
                            scroll(Row.resource(id), nil)
                        }
                    }
                    .onChange(of: browser.isQuickFind) {
                        if let id = browser.focusedID { scroll(Row.resource(id), nil) }
                    }
                    .onChange(of: browser.filterQuery) {
                        if browser.filterQuery.isEmpty {
                            if let anchor = browser.scrollAnchor ?? browser.focusedID {
                                scroll(Row.resource(anchor), .top)
                            }
                        } else if let id = browser.focusedID {
                            scroll(Row.resource(id), nil)
                        }
                    }
                }
                if browser.outlineEnabled, let count = browser.outlineProgress {
                    outlineProgress(count)
                }
                if !browser.filterQuery.isEmpty || !composition.isEmpty {
                    if let error = browser.filterError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, FolioVisualStyle.Spacing.medium)
                            .padding(.top, FolioVisualStyle.Spacing.small)
                            .accessibilityIdentifier("filterError")
                            .background(theme.bar.style)
                    }
                    filterBar
                }
            }
        }
        .modifier(BrowserFormattingScope(browser: browser))
        #if os(macOS)
        .onChange(of: ObjectIdentifier(browser)) {
            hover.cancel()
            composition = ""
            input = nil
            horizontalOffset = 0
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            groupDate = .now
        }
        .onChange(of: listColumns) { horizontalOffset = 0 }
    }

    enum Row: Hashable {
        case resource(BrowserItem.ID)
        case position(Int)
    }

    // Keep a single native list (and its input focus) when a filter switches
    // between a complete directory and a windowed result.
    private struct Rows: RandomAccessCollection {
        let items: [BrowserItem]
        let listing: DirectoryListing
        var outline: BrowserOutlineState.Rows?
        var startIndex: Int { 0 }
        var endIndex: Int { outline?.count ?? listing.total ?? items.count }
        subscript(index: Int) -> Row {
            outline == nil && listing.version == nil ? .resource(items[index].id) : .position(index)
        }
        func entry(_ row: Row) -> (position: Int, item: BrowserItem)? {
            switch row {
            case .resource(let id):
                guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
                return (index, items[index])
            case .position(let index):
                if let outline { return outline.byPosition[index].map { (index, $0.item) } }
                if listing.version == nil { return items.indices.contains(index) ? (index, items[index]) : nil }
                return listing[index].map { (index, $0) }
            }
        }
    }

    #if !os(macOS)
    private func groupedFileRows(
        snapshot: GroupedSnapshot,
        width: CGFloat,
        boundaries: FolioVisualStyle.Boundaries
    ) -> some View {
        let groupedRows = Array(snapshot.visibleRows(collapsedPaths: browser.collapsedGroupPaths).enumerated())
        let selection = Binding<Set<GroupedBrowserRow.RowID>>(
            get: {
                Set(browser.selectedIDs.map(GroupedBrowserRow.RowID.item))
            },
            set: { next in
                guard browser.selectionMode == .standard else { return }
                let ids = next.compactMap { rowID -> BrowserItem.ID? in
                    if case let .item(id) = rowID { return id }
                    return nil
                }
                browser.select(Set(ids))
            }
        )
        return Group {
            if browser.selectionMode.separatesFocus {
                let focus = Binding<GroupedBrowserRow.RowID?>(
                    get: { browser.focusedID.map(GroupedBrowserRow.RowID.item) },
                    set: { rowID in
                        guard browser.selectionMode.separatesFocus else { return }
                        if case let .item(id)? = rowID {
                            browser.focusRow(id)
                        } else {
                            browser.focusRow(nil)
                        }
                    }
                )
                List(selection: focus) {
                    ForEach(groupedRows, id: \.element.id) { index, entry in
                        groupedRowView(entry, position: index, snapshot: snapshot, width: width, boundaries: boundaries)
                    }
                }
            } else {
                List(selection: selection) {
                    ForEach(groupedRows, id: \.element.id) { index, entry in
                        groupedRowView(entry, position: index, snapshot: snapshot, width: width, boundaries: boundaries)
                    }
                }
            }
        }
        .contextMenu(forSelectionType: GroupedBrowserRow.RowID.self) { _ in } primaryAction: { selection in
            guard selection.count == 1, case let .item(id)? = selection.first,
                  let location = items.first(where: { $0.id == id })?.destination else { return }
            browser.navigate(to: location)
        }
    }

    #endif

    @ViewBuilder
    private func groupedRowView(
        _ entry: GroupedBrowserRow,
        position: Int,
        snapshot: GroupedSnapshot,
        width: CGFloat,
        boundaries: FolioVisualStyle.Boundaries
    ) -> some View {
        switch entry {
        case let .header(node, isCollapsed, depth):
            GroupHeaderRow(
                browser: browser,
                node: node,
                isCollapsed: isCollapsed,
                depth: depth,
                selectionState: browser.groupSelectionState(for: node.path, in: snapshot),
                snapshot: snapshot
            )
            .selectionDisabled(true)
            .listRowInsets(EdgeInsets(
                top: 2, leading: FolioVisualStyle.Spacing.medium,
                bottom: 2, trailing: FolioVisualStyle.Spacing.medium
            ))
        case let .item(item, _, depth):
            HStack(spacing: 0) {
                if depth > 0 {
                    Spacer().frame(width: CGFloat(depth) * 14)
                }
                row(item, position: position, plan: listLayout(width: max(200, width - CGFloat(depth) * 14)),
                    boundaries: boundaries)
                    #if !os(macOS)
                    .modifier(FavoriteDragSource(item: item))
                    .modifier(TagDragSource(item: item, browser: browser, instanceID: tags?.instanceID ?? "local"))
                    #endif
            }
            .tag(GroupedBrowserRow.RowID.item(item.id))
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(
                top: 0, leading: FolioVisualStyle.Spacing.medium,
                bottom: 0, trailing: FolioVisualStyle.Spacing.medium
            ))
        }
    }

    #if !os(macOS)
    private func fileRows(plan: BrowserListLayout, boundaries: FolioVisualStyle.Boundaries) -> some View {
        let rows = Rows(items: items, listing: browser.listing)
        let selection = Binding<Set<Row>>(
            get: {
                if rows.listing.version != nil { return Set(browser.selectedPositions.map(Row.position)) }
                return Set(browser.selectedIDs.map(Row.resource))
            },
            set: { selection in
                guard browser.selectionMode == .standard,
                      browser.listing === rows.listing else { return }
                let ids = selection.compactMap { key -> BrowserItem.ID? in
                    switch key {
                    case .resource(let id): id
                    case .position(let index): (rows.listing[index] ?? browser.selectedRows[index])?.id
                    }
                }
                if ids.count == selection.count { browser.select(Set(ids)) }
            }
        )
        return Group {
            if browser.selectionMode.separatesFocus {
                let focus = Binding<Row?>(
                    get: {
                        if rows.listing.version != nil { return browser.focusedRow.map(Row.position) }
                        return browser.focusedID.map(Row.resource)
                    },
                    set: { key in
                        guard browser.selectionMode.separatesFocus,
                              browser.listing === rows.listing else { return }
                        browser.focusRow(key.flatMap(rows.entry)?.item.id)
                    }
                )
                List(selection: focus) {
                    ForEach(rows, id: \.self) { key in
                        FileRow {
                            fileRow(key, in: rows, plan: plan, boundaries: boundaries)
                        }
                    }
                    .onMove(perform: browser.canReorderManually ? { browser.moveItems(fromOffsets: $0, toOffset: $1) } : nil)
                }
            } else {
                List(selection: selection) {
                    ForEach(rows, id: \.self) { key in
                        FileRow {
                            fileRow(key, in: rows, plan: plan, boundaries: boundaries)
                        }
                    }
                    .onMove(perform: browser.canReorderManually ? { browser.moveItems(fromOffsets: $0, toOffset: $1) } : nil)
                }
            }
        }
        .contextMenu(forSelectionType: Row.self) { _ in } primaryAction: { selection in
            guard browser.listing === rows.listing else { return }
            guard selection.count == 1, let key = selection.first,
                  let location = rows.entry(key)?.item.destination else { return }
            browser.navigate(to: location)
        }
    }

    #endif

    // Keep item lookup in the row's observation scope. ForEach can then
    // enumerate the IDs without consulting a block or building row contents.
    private struct FileRow<Content: View>: View {
        @ViewBuilder let content: () -> Content
        var body: some View { content() }
    }

    private func fileRow(_ key: Row, in rows: Rows, plan: BrowserListLayout,
                         boundaries: FolioVisualStyle.Boundaries) -> some View {
        #if os(macOS) && DEBUG
        ScrollFrameProbe.active?.work.rows += 1
        #endif
        let entry = rows.entry(key)
        return HStack {
            if let (position, item) = entry {
                row(item, position: position, plan: plan, boundaries: boundaries)
                    #if !os(macOS)
                    .modifier(FavoriteDragSource(item: item))
                    .modifier(TagDragSource(item: item, browser: browser, instanceID: tags?.instanceID ?? "local"))
                    #endif
            } else {
                Text("正在读取…").font(.callout).foregroundStyle(.secondary)
            }
        }
        .overlay(alignment: .top) {
            if entry?.item.flatOrigin?.beginsGroup == true { Divider() }
        }
        .selectionDisabled(entry == nil)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(
            top: 0, leading: FolioVisualStyle.Spacing.medium,
            bottom: 0, trailing: FolioVisualStyle.Spacing.medium
        ))
        #if !os(macOS)
        .onAppear { if case let .position(index) = key { presentedRows.insert(index) } }
        .onDisappear { if case let .position(index) = key { presentedRows.remove(index) } }
        #endif
    }

    private func row(_ item: BrowserItem, position: Int, plan: BrowserListLayout,
                     boundaries: FolioVisualStyle.Boundaries) -> some View {
        #if os(macOS)
        let showsDisclosure = browser.outlineEnabled
        #else
        let showsDisclosure = false
        #endif
        return HStack(spacing: FolioVisualStyle.Spacing.medium) {
            if browser.selectionMode == .professional {
                let selected = browser.isSelected(item.id)
                Image(systemName: selected ? FolioVisualStyle.selectionSymbol : "circle")
                    .frame(width: BrowserListLayout.selectionControlWidth)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .accessibilityLabel((selected ? "已选 " : "未选 ") + item.name)
                    .accessibilityIdentifier("selectionMark." + item.name)
                    .help("沿圆圈上下划选，空格切换选中，⇧空格快速查看")
            } else if browser.selectionMode == .checkbox {
                Toggle("勾选 " + item.name, isOn: Binding(
                    get: { browser.isSelected(item.id) },
                    set: {
                        browser.setChecked($0, for: item.id)
                        hasFocus = true
                    }
                ))
                .labelsHidden()
                #if os(macOS)
                .toggleStyle(.checkbox)
                .frame(width: showsDisclosure ? BrowserListLayout.selectionControlWidth : nil)
                #endif
                .accessibilityIdentifier("checkItem." + item.name)
            }
            FormattedBrowserRow(item: item, browser: browser) { style in
                if inColumns {
                    BrowserColumnLabel(item: item, title: highlightedName(item), style: style)
                } else {
                    columns(plan, item: item, position: position, style: style)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if theme.gridLines { Divider().allowsHitTesting(false) }
        }
        .overlay(alignment: showsDisclosure ? .trailing : .leading) {
            if browser.selectionMode == .standard, theme.marksSelection, browser.isSelected(item.id) {
                Image(systemName: FolioVisualStyle.selectionSymbol)
                    .font(.caption)
                    .alignmentGuide(.trailing) { dimensions in
                        dimensions[.leading] - FolioVisualStyle.Spacing.small
                    }
                    .offset(x: showsDisclosure ? 0 : -FolioVisualStyle.Spacing.medium)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if browser.selectionMode.separatesFocus && hasFocus && browser.focusedID == item.id {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(.primary, lineWidth: boundaries.focusWidth)
                    .accessibilityHidden(true)
                    .padding(.horizontal, -FolioVisualStyle.Spacing.small)
                    .allowsHitTesting(false)
            }
        }
    }

    private func outlineProgress(_ count: Int) -> some View {
        HStack(spacing: FolioVisualStyle.Spacing.medium) {
            ProgressView().controlSize(.small)
            Text("已展开 \(count) 个目录").lineLimit(1)
            Spacer(minLength: 0)
            Button("停止") {
                browser.stopExpanding()
                hasFocus = true
            }
            .accessibilityIdentifier("stopFileExpansion")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fileExpansionProgress")
        .controlSize(.small)
        .font(.callout)
        .padding(FolioVisualStyle.Spacing.medium)
        .background(theme.bar.style)
    }

    private var filterBar: some View {
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            Button {
                browser.toggleQuickFind()
                hasFocus = true
            } label: {
                Label(browser.isQuickFind ? "快速定位" : "即时过滤",
                      systemImage: browser.isQuickFind ? "scope" : "line.3.horizontal.decrease.circle")
            }
            .lineLimit(1)
            .accessibilityIdentifier("toggleQuickFind")
            .help(browser.isQuickFind ? "切换为即时过滤" : "切换为快速定位")
            if browser.isLive {
                BrowserFilterMenu(browser: browser)
                    .onChange(of: browser.filterOptions) { hasFocus = true }
            }
            Text("\(browser.filterQuery)\(Text(verbatim: composition).underline())")
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("filterQuery")
            Group {
                if browser.filterError != nil {
                    Text("上次结果")
                } else if browser.listing.version != nil && browser.isQuickFind {
                    Text(browser.listing.locatedID == nil ? "未找到" : "已定位")
                } else if let total = browser.listing.total {
                    Text("可见 \(total) 项")
                } else {
                    Text("匹配 \(browser.matchCount) 项")
                }
            }
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("filterCount")
            Button("清除", systemImage: "xmark.circle.fill") {
                browser.updateFilter("")
                hasFocus = true
            }
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(FolioVisualStyle.Spacing.medium)
        .background(theme.bar.style)
    }

    private func highlightedName(_ item: BrowserItem) -> Text {
        guard let ranges = browser.matchRanges(for: item), !ranges.isEmpty else {
            return Text(item.name)
        }
        var title = AttributedString(item.name)
        for range in ranges {
            guard let span = Range(range, in: title) else { continue }
            if browser.isSelected(item.id) || contrast == .increased {
                title[span].underlineStyle = .single
            } else {
                title[span].backgroundColor = Color.yellow.opacity(0.45)
            }
            title[span].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(title)
    }

    private var snapshot: GroupedSnapshot? {
        if browser.showsRecentFiles { return .recentFiles(items, now: groupDate) }
        guard browser.groupSpec.isGrouped && browser.canSortAndGroupLocally else { return nil }
        return browser.groupedSnapshot(for: items)
    }

    // Keep the initial responsive layout. Shift-wheel reveals only the
    // columns hidden at this width, moving header and rows together.
    private var listColumns: [FileListColumn] {
        if browser.showsRecentFiles { return [] }
        if browser.viewSource == nil { return FileViewConfiguration(columns: browser.viewColumns).listColumns }
        return browser.viewConfiguration.listColumns
    }

    private func listLayout(width: CGFloat) -> BrowserListLayout {
        #if os(macOS) && DEBUG
        ScrollFrameProbe.active?.work.layouts += 1
        #endif
        return BrowserListLayout(
            width: width, columns: listColumns, split: showsMultipleBrowserPanes,
            automatic: browser.listLayout == nil, flat: browser.flatOptions != nil,
            separatesFocus: browser.selectionMode.separatesFocus,
            horizontalOffset: horizontalOffset, pins: browser.manualOrderSnapshot
        )
    }

    private func columns(_ plan: BrowserListLayout, item: BrowserItem?, position: Int = 0,
                         style: RowStyle = RowStyle()) -> some View {
        columnContent(plan, item: item, position: position, style: style)
            .padding(.leading, -plan.offset)
            .padding(.trailing, plan.offset - plan.extra)
            .clipped()
    }

    private func columnContent(_ plan: BrowserListLayout, item: BrowserItem?, position: Int, style: RowStyle) -> some View {
        let rule = FolioColumnRule(enabled: theme.gridLines, height: item == nil ? nil : metrics.rowHeight)
        return HStack(spacing: FolioVisualStyle.Spacing.medium) {
            if let item {
                HStack(spacing: FolioVisualStyle.Spacing.small) {
                    HStack(spacing: 0) {
                        #if os(macOS)
                        if browser.outlineEnabled {
                            outlineMarker(item, plan: plan)
                        }
                        #endif
                        FolioDensityLabel(title: style.title(highlightedName(item))) {
                            #if os(macOS)
                            ListFileIcon(item: item, style: style, points: metrics.fileIconSize, position: position,
                                         schedule: viewport.icons, browser: browser)
                            #else
                            Image(item: item, style: style).fileIconSize(metrics.fileIconSize)
                            #endif
                        }
                        .foregroundStyle(.primary)
                        .help(item.recentFile?.url.path ?? item.name)
                    }
                    if let tags {
                        ListTagMarks(tags: tags.tags(for: item), showsSymbols: theme.marksSelection)
                    }
                    if browser.isExpanding(item) {
                        ProgressView().controlSize(.mini).allowsHitTesting(false)
                    } else if let issue = browser.outlineError(item) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .accessibilityLabel(issue)
                            .help(issue)
                    }
                    style.badgeImage(for: item)
                    if browser.collectionID == nil ? plan.pins.isPinned(item.id) : browser.isPinned(item.id) {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("已置顶")
                            .accessibilityIdentifier("pinnedBadge." + item.name)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if browser.showsRecentFiles {
                Text("名称").frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: FolioVisualStyle.Spacing.small) {
                    sortableColumnHeader(title: "名称", columnID: "name", key: .name(), alignment: .leading)
                        .padding(.leading, FolioVisualStyle.Spacing.small)
                    if browser.canReorderManually || browser.manualOrderMode == .manual || browser.hasPinnedItems {
                        manualOrderHeaderMenu
                    }
                    sortGroupPopoverButton
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let options = browser.flatOptions {
                HStack(spacing: FolioVisualStyle.Spacing.small) {
                    if let origin = item?.flatOrigin {
                        if options.mode == .grouped {
                            if origin.beginsGroup {
                                Image(directoryAt: browser.currentLocation?.replacingPath(origin.path))
                                    .fileIconSize(metrics.fileIconSize)
                            } else {
                                Image(systemName: "arrow.turn.down.right").accessibilityHidden(true)
                            }
                        }
                        Text(verbatim: origin.label)
                            .fontWeight(origin.beginsGroup ? .semibold : .regular)
                            .truncationMode(.head)
                            .help(origin.label)
                    } else {
                        Text(options.mode == .grouped ? "按来源目录分组" : "来源目录")
                    }
                }
                .frame(width: plan.width * 0.43, alignment: .leading)
                .modifier(rule)
            }
            if browser.showsRecentFiles {
                RecentFileColumns(item: item, width: plan.width, rule: rule)
            }
            ForEach(plan.shown) { column in
                let trailing = column.id == .standard(.size) || column.id == .standard(.modified)
                metadata(column, item: item, style: style)
                    .minimumScaleFactor(item == nil ? 1 : theme.metadataScale)
                    .frame(width: CGFloat(column.width), alignment: trailing ? .trailing : .leading)
                    .modifier(rule)
            }
        }
        .font(item == nil ? Self.columnHeaderFont : theme.metadataFont)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    #if os(macOS)
    private func outlineMarker(_ item: BrowserItem, plan: BrowserListLayout) -> some View {
        let depth = browser.outlineDepth(of: item.id)
        // Reserve enough room for the disclosure button, icon and filename at
        // every depth. Metadata columns retain the same x positions on all rows.
        let metadata = plan.shown.reduce(0) { $0 + CGFloat($1.width) + FolioVisualStyle.Spacing.medium }
        let available = plan.width + plan.extra - metadata - 2 * NativeFileTable.horizontalInset
            - (browser.selectionMode.separatesFocus ? BrowserListLayout.selectionColumnWidth : 0)
        let indent = min(CGFloat(depth) * 15, max(0, available - 92))
        return Group {
            if browser.canExpand(item) {
                let expanded = browser.isExpanded(item)
                FileDisclosure(browser: browser, item: item, expanded: expanded) { recursive in
                    browser.setExpanded(!browser.isExpanded(item), item: item, recursive: recursive)
                    hasFocus = true
                }
                .disabled(browser.requestID != nil)
            } else {
                Color.clear.accessibilityHidden(true)
            }
        }
        .frame(width: FileDisclosure.width, height: min(18, metrics.rowHeight))
        // Split the space around the button without moving the file icon.
        .padding(.leading, indent + FolioVisualStyle.Spacing.small / 2)
        .padding(.trailing, FolioVisualStyle.Spacing.small / 2)
    }
    #endif

    @ViewBuilder private func metadata(_ column: FileListColumn, item: BrowserItem?, style: RowStyle) -> some View {
        switch column.id {
        case .standard(.kind):
            if let item {
                let label = item.typeLabel
                Text(label).formatTint(style.kind).help(label)
            } else {
                sortableColumnHeader(title: "类型", columnID: "kind", key: .kind, alignment: .leading)
            }
        case .standard(.size):
            sizeColumn(item, tint: style.size)
        case .standard(.modified):
            if let item {
                let label = item.modifiedLabel
                Text(label).formatTint(style.modified).help(label)
            } else {
                sortableColumnHeader(title: "修改时间", columnID: "modified", key: .modified,
                                     defaultDirection: .desc, alignment: .trailing)
            }
        case let .attribute(id):
            if let attributes, let attributeSelection,
               let field = attributes.listFields(project: attributeSelection.projectScope).first(where: { $0.id == id }) {
                if let item {
                    ListAttributeCell(browser: browser, item: item, field: field, session: attributes,
                                      selection: attributeSelection, tint: style.attributes)
                } else {
                    let title = BrowserCalendar.label(field)
                    HStack(spacing: 3) {
                        Text(verbatim: title).help(title)
                        if field.readOnly || field.valueType == .formula {
                            columnHeaderIcon("lock").accessibilityLabel("只读")
                        }
                    }
                }
            } else {
                Text(item == nil ? "属性不可用" : "—")
            }
        }
    }

    private var manualOrderHeaderMenu: some View {
        // Manual order and pinning belong to the current directory's scope.
        let ids = browser.selectedIDs
        let selected = browser.outlineActive && ids.contains { browser.outlineParent(of: $0) != nil } ? [] : ids
        let singleSelected = selected.count == 1 ? selected.first : nil
        return Menu {
            if !selected.isEmpty {
                let allPinned = selected.allSatisfy(browser.isPinned)
                Button(allPinned ? "取消置顶" : "置顶所选", systemImage: allPinned ? "pin.slash" : "pin") {
                    browser.setPinned(!allPinned, for: selected)
                }
            }
            if let itemID = singleSelected, browser.canReorderManually {
                Button("上移", systemImage: "arrow.up") {
                    browser.moveItem(itemID, by: -1)
                }
                Button("下移", systemImage: "arrow.down") {
                    browser.moveItem(itemID, by: 1)
                }
            }
            if browser.manualOrderMode == .manual || browser.hasPinnedItems {
                if !selected.isEmpty { Divider() }
                if browser.manualOrderMode == .manual {
                    Button("恢复自动排序", systemImage: "arrow.uturn.backward") {
                        browser.restoreAutomaticSort(clearPins: false)
                    }
                    .accessibilityIdentifier("restoreAutoSort")
                }
                if browser.hasPinnedItems {
                    Button(browser.manualOrderMode == .manual ? "恢复自动排序并取消置顶" : "取消全部置顶",
                           systemImage: "pin.slash") {
                        browser.restoreAutomaticSort(clearPins: true)
                    }
                }
            }
        } label: {
            columnHeaderIcon(browser.manualOrderMode == .manual ? "line.3.horizontal.decrease" : "pin")
                .foregroundStyle(browser.manualOrderMode == .manual || browser.hasPinnedItems ? .primary : .secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("手动排序与置顶")
        .accessibilityIdentifier("manualOrderMenu")
        .help("拖动行可调整手动顺序，或在此置顶与恢复自动排序")
    }

    private func sortableColumnHeader(
        title: String,
        columnID: String,
        key: SortKey,
        defaultDirection: SortDirection = .asc,
        alignment: Alignment
    ) -> some View {
        let direction = columnSortDirection(columnID)
        let help = browser.canSortAndGroupLocally ? "点击按\(title)切换升序/降序" : title
        return columnHeader(title, direction: direction, alignment: alignment)
            .contentShape(Rectangle())
            .onTapGesture {
                guard browser.canSortAndGroupLocally else { return }
                browser.sortByColumn(key, defaultDirection: defaultDirection)
            }
            .help(direction.map { "\(title)\($0.title)。\(help)" } ?? help)
    }

    private static let columnHeaderFont: Font = .caption.weight(.medium)

    private func columnHeaderIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(Self.columnHeaderFont)
    }

    private func columnSortDirection(_ columnID: String) -> SortDirection? {
        guard browser.canSortAndGroupLocally, browser.manualOrderMode != .manual else { return nil }
        let sizeOrder = browser.directorySizes.order
        if browser.isLive, browser.directory?.collection == nil, sizeOrder != .name {
            return columnID == "size" ? (sizeOrder == .largest ? .desc : .asc) : nil
        }
        let primary = browser.sortSpec.primaryKey
        return primary?.key.matchesColumnID == columnID ? primary?.direction : nil
    }

    private func columnHeader(_ title: String, direction: SortDirection?, alignment: Alignment) -> some View {
        HStack(spacing: 3) {
            if alignment == .trailing, let direction {
                columnHeaderIcon(direction.symbol)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(Self.columnHeaderFont)
            if alignment == .leading, let direction {
                columnHeaderIcon(direction.symbol)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(direction == nil ? .secondary : theme.accent ?? .primary)
    }

    private var sortGroupPopoverButton: some View {
        @Bindable var browser = browser
        let hasActiveConfig = browser.groupSpec.isGrouped || !browser.sortSpec.isDefault
        return Button {
            browser.showsSortGroupPanel.toggle()
        } label: {
            columnHeaderIcon(browser.groupSpec.isGrouped ? "rectangle.3.group.fill" : "arrow.up.arrow.down.circle")
                .foregroundStyle(hasActiveConfig ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("排序与分组")
        .accessibilityValue(hasActiveConfig ? "已自定义" : "默认")
        .accessibilityIdentifier("sortGroupButton")
        .help("打开多级列排序与分组面板")
        .popover(isPresented: $browser.showsSortGroupPanel, arrowEdge: .bottom) {
            SortGroupPanelView(browser: browser, items: browser.listing.version == nil ? items : browser.visibleItems)
        }
    }

    @ViewBuilder
    private func sizeColumn(_ item: BrowserItem?, tint: RowStyle.Tint?) -> some View {
        if let item {
            Text(item.kind == .file ? item.sizeLabel : "").formatTint(tint)
        } else if browser.flatOptions == nil, browser.sizeClient != nil,
                  let source = browser.currentLocation?.fileLocation?.source {
            let direction = columnSortDirection("size")
            Menu {
                DirectorySizeOptions(browser: browser, source: source)
            } label: {
                columnHeader("大小", direction: direction, alignment: .trailing)
            }
            .menuStyle(.borderlessButton)
            .accessibilityIdentifier("directorySizeOptions")
            .accessibilityLabel("大小")
            .accessibilityValue(direction?.title ?? "")
            .help("按文件大小排序，或设置树状图和预览的目录统计方式")
        } else {
            sortableColumnHeader(title: "大小", columnID: "size", key: .size,
                                 defaultDirection: .desc, alignment: .trailing)
        }
    }
}

/// Observe the moving anchor here so scrolling doesn't rebuild the ScrollViewReader content.
/// Two tabs can have the same version. Capture the anchor before the first viewport report.
struct BrowserScrollRestoration: ViewModifier {
    let browser: BrowserState
    let scrollToTop: (BrowserFileList.Row) -> Void

    private struct Target: Equatable {
        let browser: ObjectIdentifier
        let version: UInt64?
    }

    func body(content: Content) -> some View {
        let target = Target(browser: ObjectIdentifier(browser), version: browser.listing.version)
        content.task(id: target) { [anchor = browser.scrollAnchor] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            guard let window = browser.directory?.window else {
                if browser.filterQuery.isEmpty, let anchor {
                    scrollToTop(.resource(anchor))
                }
                return
            }
            if browser.outlineActive, let anchor, browser.outlineIndex(of: anchor) != nil {
                scrollToTop(.resource(anchor))
                return
            }
            let position = anchor.flatMap(window.index)
            let row = browser.filterQuery.isEmpty ? position ?? window.initialRow : window.initialRow
            scrollToTop(.position(row))
            browser.showRows(row..<(row + 1))
        }
    }
}

private struct ListTagMarks: View {
    let tags: [TagRecord]
    let showsSymbols: Bool

    var body: some View {
        if !tags.isEmpty {
            let names = tags.map(\.name).joined(separator: "、")
            HStack(spacing: 2) {
                ForEach(tags.prefix(3)) { tag in
                    if showsSymbols {
                        Image(systemName: tag.symbolName)
                            .font(.caption)
                    } else {
                        Circle().fill(tag.tint)
                            .frame(width: 8, height: 8)
                            .overlay { Circle().strokeBorder(.background, lineWidth: 0.5) }
                    }
                }
                if tags.count > 3 { Text("+\(tags.count - 3)").font(.caption2) }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("标签，" + names)
            .accessibilityIdentifier("rowTags")
            .help(names)
        }
    }
}
