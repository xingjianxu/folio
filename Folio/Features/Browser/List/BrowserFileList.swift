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
    var copyRows: [CopyTarget] = []
    var attributes: AttributeSession?
    var attributeSelection: LiveInspectorAttributes.Selection?

    @Environment(\.folioTheme) private var theme
    @Environment(\.folioRowMetrics) private var metrics
    @Environment(\.paneNavigation) private var navigation
    @Environment(\.showsMultipleBrowserPanes) private var showsMultipleBrowserPanes
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @Environment(TagSession.self) private var tags: TagSession?
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var hasFocus: Bool

    private var isSource: Bool { layout == nil || layout?.activePane.browser === (browser.archiveOwner ?? browser) }

    private var inColumns: Bool { browser.viewKind == .columns && browser.viewSource != nil }

    private var listLabel: String {
        if browser.isArchiveListing { return "压缩包成员" }
        if isSource { return "源面板文件列表" }
        return layout?.targetPane?.browser === browser ? "目标面板文件列表" : "文件列表"
    }

    @State private var input: BrowserFilterInput?
    @State private var quickLook: LocalPreview?
    @State private var groupDate = Date.now
    @State private var composition = ""
    @State private var preview: SamplePreview?
    @State private var viewport = BrowserViewport()
    @State private var hover = HoverPreviewSession()
    @State private var columnError: String?

    var body: some View {
        let boundaries = FolioVisualStyle.Boundaries(contrast: contrast, reduceTransparency: theme.bar == .opaque)
        // Match the native cell padding, including the leading selection mark.
        let customHeader = inColumns || browser.presentedKind != .list
        let headerInset = NativeFileTable.horizontalInset
        GeometryReader { geometry in
            let groupedSnapshot = snapshot
            let plan = listLayout(width: geometry.size.width)
            let grid = BrowserGridLayout(kind: browser.presentedKind,
                                         size: browser.iconSize, width: geometry.size.width)
            let groups = grid == nil ? groupedSnapshot.map { browser.visibleGroupedRows(for: $0) } : nil
            VStack(spacing: 0) {
                if customHeader {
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
                                sortGroupPopoverButton
                            }
                            .font(.callout)
                            .lineLimit(1)
                        } else if inColumns {
                            HStack {
                                BrowserColumnTitle(name: browser.listing.name ?? "", active: true)
                                sortGroupPopoverButton
                            }
                        }
                    }
                    .padding(.leading, grid == nil && browser.selectionMode.separatesFocus
                             ? BrowserListLayout.selectionColumnWidth : 0)
                    .padding(.horizontal, headerInset)
                    .padding(.vertical, FolioVisualStyle.Spacing.small)
                    .background(theme.bar.style)
                    .accessibilityAddTraits(.isHeader)
                    Divider()
                }
                if let groupedSnapshot, !browser.showsRecentFiles {
                    ActiveGroupBar(browser: browser, snapshot: groupedSnapshot)
                    Divider()
                }
                ScrollViewReader { proxy in
                    let scroll: (Row, UnitPoint?) -> Void = { row, anchor in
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
                        proxy.scrollTo(row, anchor: anchor)
                    }
                    Group {
                        if let grid {
                            BrowserFileGrid(browser: browser, items: items, snapshot: groupedSnapshot,
                                            grid: grid, title: highlightedName, hasFocus: $hasFocus)
                                .id(ObjectIdentifier(browser))
                        } else {
                            nativeTable(plan: plan, groupedSnapshot: groupedSnapshot, grouped: groups, boundaries: boundaries)
                        }
                    }
                    .overlay {
                        if !browser.isArchiveListing, grid == nil, SettingsStore.shared.active[.hoverPreview] == .flag(true) {
                            let listing = browser.listing
                            HoverPreviewOverlay(session: hover, localFiles: browser.localFiles) { row in
                                let row = row - copyRows.count
                                guard row >= 0 else { return nil }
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
                    .accessibilityLabel(listLabel)
                    .focused($hasFocus)
                    .task(id: isSource ? browser.listFocusRequest : nil) {
                        guard isSource else { return }
                        // A restored task may be installing both native lists this turn.
                        await Task.yield()
                        // Clicking another pane’s address activates it and starts editing in the same turn.
                        if !Task.isCancelled, navigation?.edit?.browser !== browser { hasFocus = true }
                    }
                    .environment(\.defaultMinListRowHeight, metrics.rowHeight)
                    .sheet(item: $preview, onDismiss: { hasFocus = true }) { session in
                        SamplePreviewView(preview: session)
                    }
                    .onChange(of: browser.quickLookRequest) { _, id in
                        guard let id else { return }
                        browser.quickLookRequest = nil
                        guard isSource, browser.quickLookTarget == id else { return }
                        if browser.isLive {
                            guard quickLook == nil else { return }
                            quickLook = LocalPreview(browser: browser, focus: id == browser.focusedID ? nil : id)
                            return
                        }
                        preview = SamplePreview(browser: browser, focus: id)
                    }
                    .onKeyPress(.space, phases: .down) { press in
                        guard browser.nameEdit == nil, hasFocus, composition.isEmpty else { return .ignored }
                        if press.modifiers.isEmpty {
                            if !browser.filterQuery.isEmpty, browser.filterOptions.acceptsSpaces {
                                browser.updateFilter(browser.filterQuery + " ")
                                return .handled
                            }
                            if browser.selectionMode == .professional {
                                browser.toggleFocusedSelection()
                                return .handled
                            }
                            // The configurable preview command is handled by ShortcutInput.
                            return .ignored
                        } else if press.modifiers != .shift || browser.selectionMode != .professional {
                            return .ignored
                        }
                        if browser.isArchiveListing {
                            if let owner = browser.archiveOwner, let target = owner.archive?.openTarget {
                                owner.activateMember(target, preview: true)
                            }
                            return .handled
                        }
                        if browser.isLive {
                            quickLook = LocalPreview(browser: browser)
                            return .handled
                        }
                        guard let session = SamplePreview(browser: browser) else { return .ignored }
                        preview = session
                        return .handled
                    }
                    .background {
                        // Let the enclosing horizontal scroll view handle column navigation.
                        if !inColumns {
                            BrowserPointerInput(browser: browser)
                            // The filmstrip owns horizontal scrolling, including Shift-wheel.
                            .padding(.bottom, grid?.gallery == true
                                     ? BrowserGridLayout.stripHeight + 2 * BrowserGridLayout.inset : 0)
                        }
                    }
                    .overlayPreferenceValue(FileGridBounds.self) { cells in
                        GeometryReader { geometry in
                            FileContextMenu(browser: browser, viewport: viewport, listHasFocus: hasFocus,
                                            gridItems: grid == nil ? nil : cells.map { ($0.item, geometry[$0.bounds]) }) { id in
                                quickLook = LocalPreview(browser: browser, focus: id)
                            }
                        }
                    }
                    .modifier(LocalQuickLook(browser: browser, session: $quickLook, isSource: isSource) {
                        hasFocus = true
                    })
                    .onKeyPress { _ in
                        guard browser.flatOptions == nil, browser.nameEdit == nil else { return .ignored }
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
                    .modifier(BrowserScrollRestoration(browser: browser) { row in
                        scroll(row, .top)
                    })
                    .onChange(of: grid) {
                        if isSource { browser.listFocusRequest = UUID() }
                        guard grid?.masonry != true else { return }
                        let focus = grid?.gallery == true ? browser.focusedID : nil
                        guard let anchor = focus ?? browser.arrangementAnchor else { return }
                        if let row = browser.directory?.window?.index(of: anchor)
                            ?? browser.selectedRows.first(where: { $0.value.id == anchor })?.key {
                            scroll(Row.position(row), .center)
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
                        if isSource && browser.nameEdit == nil { hasFocus = true }
                    }
                    .onChange(of: browser.requestID) {
                        guard browser.requestID == nil, browser.directory?.window == nil else { return }
                        if let anchor = browser.visibleScrollAnchor {
                            scroll(Row.resource(anchor), .top)
                        } else if let id = browser.focusedID {
                            scroll(Row.resource(id), nil)
                        }
                    }
                    .onChange(of: browser.isQuickFind) {
                        if let id = browser.focusedID { scroll(Row.resource(id), nil) }
                    }
                    .onChange(of: browser.filterQuery) {
                        if let anchor = browser.visibleScrollAnchor {
                            scroll(Row.resource(anchor), .top)
                        } else if let id = browser.focusedID {
                            scroll(Row.resource(id), browser.filterQuery.isEmpty ? .top : nil)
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
        .onChange(of: ObjectIdentifier(browser)) {
            hover.cancel()
            composition = ""
            input = nil
        }
        .alert("无法保存列表列设置", isPresented: Binding(
            get: { columnError != nil }, set: { if !$0 { columnError = nil } }
        )) {
            Button("好") { columnError = nil }
        } message: { Text(columnError ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            groupDate = .now
        }
    }

    enum Row: Hashable {
        case resource(BrowserItem.ID)
        case position(Int)
    }

    @ViewBuilder
    private func groupedRowView(
        _ entry: GroupedBrowserRow,
        position: Int,
        snapshot: GroupedSnapshot,
        plan: BrowserListLayout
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
        case let .item(item, _, depth):
            HStack(spacing: 0) {
                if depth > 0 {
                    Spacer().frame(width: CGFloat(depth) * 14)
                }
                row(item, position: position, plan: plan)
            }
        }
    }

    // Observe paged row lookups inside the reusable cell, not at the table level.
    private struct FileRow<Content: View>: View {
        @ViewBuilder let content: () -> Content
        var body: some View { content() }
    }

    private func fileRow(_ index: Int, listing: DirectoryListing, outline: BrowserOutlineState.Rows?,
                         plan: BrowserListLayout) -> some View {
        #if DEBUG
        ScrollFrameProbe.active?.work.rows += 1
        #endif
        let item: BrowserItem?
        if let outline {
            item = outline.byPosition[index]?.item
        } else if listing.version != nil {
            item = listing[index]
        } else {
            item = items.indices.contains(index) ? items[index] : nil
        }
        return HStack {
            if let item {
                row(item, position: index, plan: plan)
            } else {
                Text("正在读取…").font(.callout).foregroundStyle(.secondary)
            }
        }
        .overlay(alignment: .top) {
            if item?.flatOrigin?.beginsGroup == true { Divider() }
        }
    }

    private func row(_ item: BrowserItem, position: Int, plan: BrowserListLayout) -> some View {
        let showsDisclosure = browser.outlineEnabled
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
                .toggleStyle(.checkbox)
                .frame(width: showsDisclosure ? BrowserListLayout.selectionControlWidth : nil)
                .accessibilityIdentifier("checkItem." + item.name)
            }
            FormattedBrowserRow(item: item, browser: browser) { style in
                if inColumns {
                    BrowserColumnLabel(item: item, title: highlightedName(item), style: style, browser: browser)
                } else {
                    nameCell(item, plan: plan, position: position, style: style)
                        .font(theme.metadataFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, Self.nameInset)
                }
            }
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
        if browser.showsRecentFiles { return browser.recentFilesGroupedSnapshot(items: items, now: groupDate) }
        guard browser.groupSpec.isGrouped && browser.canSortAndGroupLocally else { return nil }
        return browser.groupedSnapshot(forVisibleItems: items)
    }

    // Keep enabled fields separate from this pane's initial visible subset.
    private var listColumns: [FileListColumn] { browser.listColumns }

    private func listLayout(width: CGFloat) -> BrowserListLayout {
        #if DEBUG
        ScrollFrameProbe.active?.work.layouts += 1
        #endif
        return BrowserListLayout(
            width: width, columns: listColumns, split: showsMultipleBrowserPanes,
            automatic: browser.usesAutomaticListColumns
        )
    }

    private func nameCell(_ item: BrowserItem, plan: BrowserListLayout, position: Int, style: RowStyle) -> some View {
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            HStack(spacing: 0) {
                if browser.outlineEnabled {
                    outlineMarker(item, plan: plan)
                }
                FolioDensityLabel(title: style.title(highlightedName(item)).renamable(item, in: browser)) {
                    ListFileIcon(item: item, style: style, points: metrics.fileIconSize, position: position,
                                 schedule: viewport.icons, browser: browser)
                }
                .foregroundStyle(.primary)
                .help(item.recentFile?.url.path ?? item.flatOrigin?.label ?? item.name)
            }
            if let origin = item.flatOrigin, origin.beginsGroup,
               browser.temporaryColumns?.contains(where: { $0.field == .origin }) != true {
                Text(verbatim: origin.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(origin.label)
            }
            if let tags, !browser.isArchiveListing {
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func originCell(_ item: BrowserItem, options: FlatOptions) -> some View {
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            if let origin = item.flatOrigin {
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
    }

    private struct HeaderAccessory: View {
        let position: BrowserViewport.HeaderPosition
        let inset: CGFloat
        let button: AnyView

        var body: some View {
            button.frame(width: 22, height: 24)
                .allowsHitTesting(position.offset < inset + 43)
                .offset(x: inset + 32 - position.offset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
        }
    }

    private func nativeTable(plan: BrowserListLayout, groupedSnapshot: GroupedSnapshot?,
                             grouped: [GroupedBrowserRow]?, boundaries: FolioVisualStyle.Boundaries) -> some View {
        let listing = browser.listing
        let outline = browser.outlineActive ? browser.outline.rows : nil
        let fields = attributes?.listFields(project: attributeSelection?.projectScope) ?? []
        let layout = inColumns ? nil : FileTableLayout(browser: browser, plan: plan, enabled: listColumns, fields: fields)
        return NativeFileTable(
            browser: browser, viewport: viewport, listing: listing, items: items,
            groups: grouped, outline: outline, label: listLabel, metrics: metrics, copyRows: copyRows,
            columns: layout, columnError: { columnError = $0 },
            detail: { item, field in
                AnyView(FormattedBrowserRow(item: item, browser: browser, registersGit: false) { style in
                    detailCell(item, field: field, style: style)
                }
                .font(theme.metadataFont).minimumScaleFactor(theme.metadataScale)
                .foregroundStyle(.secondary).lineLimit(1))
            },
            attributeLabel: { item, field in
                guard case let .file(.attribute(id)) = field,
                      let definition = fields.first(where: { $0.id == id }) else { return nil }
                return attributes?.columnText(for: item, field: definition)
            },
            focusWidth: browser.selectionMode.separatesFocus && hasFocus ? boundaries.focusWidth : 0
        ) { index in
            if let grouped, let groupedSnapshot {
                return AnyView(groupedRowView(grouped[index], position: index, snapshot: groupedSnapshot, plan: plan))
            }
            return AnyView(FileRow {
                fileRow(index, listing: listing, outline: outline, plan: plan)
            })
        }
        .overlay(alignment: .topLeading) {
            if let layout, !browser.showsRecentFiles {
                HeaderAccessory(position: viewport.header, inset: layout.nameInset, button: AnyView(sortGroupPopoverButton))
            }
        }
    }

    @ViewBuilder
    private func detailCell(_ item: BrowserItem, field: FileTableColumn.Field, style: RowStyle) -> some View {
        switch field {
        case let .file(id): metadata(id, item: item, style: style)
        case .origin:
            if let options = browser.flatOptions { originCell(item, options: options) }
        case .folder: RecentFileColumns.folder(item, metrics: metrics)
        case .opened: RecentFileColumns.opened(item)
        case .name: EmptyView()
        }
    }

    private static let nameInset: CGFloat = 3

    private func outlineMarker(_ item: BrowserItem, plan: BrowserListLayout) -> some View {
        let depth = browser.outlineDepth(of: item.id)
        // Reserve enough room for the disclosure button, icon and filename at
        // every depth. Metadata columns retain the same x positions on all rows.
        let metadata = plan.shown.reduce(0) { $0 + CGFloat($1.width) }
        let nameWidth = browser.listNameWidth.map(CGFloat.init) ?? (plan.width - metadata)
        let available = nameWidth - NativeFileTable.horizontalInset - 6 - Self.nameInset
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

    @ViewBuilder private func metadata(_ id: FileListColumn.ID, item: BrowserItem, style: RowStyle) -> some View {
        switch id {
        case .standard(.kind):
            let label = item.typeLabel
            Text(label).formatTint(style.kind).help(label)
        case .standard(.size):
            Text(item.kind == .file ? item.sizeLabel : "").formatTint(style.size)
        case .standard(.modified):
            let label = item.modifiedLabel
            Text(label).formatTint(style.modified).help(label)
        case .standard(.accessed):
            let label = item.accessedLabel
            Text(label).help(label)
        case let .archive(field):
            let label = field.label(for: item.resource)
            Text(label).formatTint(style.size).help(label)
        case let .attribute(id):
            if let attributes, let attributeSelection,
               let field = attributes.listFields(project: attributeSelection.projectScope).first(where: { $0.id == id }) {
                ListAttributeCell(browser: browser, item: item, field: field, session: attributes,
                                  selection: attributeSelection, tint: style.attributes)
            } else {
                Text("—")
            }
        }
    }

    private var sortGroupPopoverButton: some View {
        @Bindable var browser = browser
        let hasActiveConfig = browser.groupSpec.isGrouped || !browser.sortSpec.isDefault
        return Button {
            browser.showsSortGroupPanel.toggle()
        } label: {
            Image(systemName: browser.groupSpec.isGrouped ? "rectangle.3.group.fill" : "arrow.up.arrow.down.circle")
                .font(.caption.weight(.medium))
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
        content.task(id: target) { [anchor = browser.visibleScrollAnchor] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            guard let window = browser.directory?.window else {
                if let anchor {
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
