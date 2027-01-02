import SwiftUI

// Resolve the bounds of materialized cells after scrolling and layout, including
// grouped grids, the horizontal gallery strip and variable-height masonry tiles.
struct FileGridBounds: PreferenceKey {
    typealias Value = [(item: BrowserItem, bounds: Anchor<CGRect>)]
    static var defaultValue: Value { [] }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        value.append(contentsOf: nextValue())
    }
}

struct BrowserFileGrid: View {
    typealias Row = BrowserFileList.Row

    struct ActivationIdentity: Hashable {
        private let itemID: BrowserItem.ID
        private let resourceID: FolioResourceID?
        private let address: FolioAddress?
        private let location: BrowserLocation?

        init(_ item: BrowserItem, in location: BrowserLocation?) {
            itemID = item.id
            resourceID = item.resource?.id
            address = item.resource?.address
            self.location = location
        }
    }

    let browser: BrowserState
    let items: [BrowserItem]
    let snapshot: GroupedSnapshot?
    let grid: BrowserGridLayout
    let title: (BrowserItem) -> Text
    @FocusState.Binding var hasFocus: Bool
    @State private var rangeAnchor: BrowserItem.ID?
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @State private var input = BrowserViewport()

    private struct MasonryContentID: Hashable {
        let listingID: ObjectIdentifier
        let snapshotRevision: UInt64
        let windowID: UUID?
        let sortSpec: SortSpec
        let groupSpec: GroupSpec
        let collapsedGroups: Set<GroupPath>
        let filterQuery: String
        let isQuickFind: Bool
        let filterOptions: BrowserFilterOptions
        let showsHidden: Bool
        let tagFilterKeys: Set<String>?
        let flatOptions: FlatOptions?
        let total: Int
    }

    var body: some View {
        let window = browser.directory?.window
        let groups = snapshot.map { browser.visibleGroupedRows(for: $0) }
        let ordered = groups?.compactMap { row -> BrowserItem? in
            if case .item(let item, _, _) = row { return item }
            return nil
        } ?? items
        GeometryReader { bounds in
            let viewport = grid.gallery ? bounds.size.width : bounds.size.height
            let total = window?.total ?? ordered.count
            let visible: @Sendable (GeometryProxy) -> Range<Int> = { [grid] geometry in
                let frame = geometry.frame(in: .scrollView)
                return grid.visibleRows(offset: grid.gallery ? -frame.minX : -frame.minY,
                                        viewport: viewport, total: total)
            }
            let report: (Range<Int>) -> Void = { rows in
                guard !rows.isEmpty, browser.requestID == nil,
                      browser.directory?.window?.version == window?.version else { return }
                if window != nil {
                    browser.showRows(rows)
                } else if snapshot == nil, ordered.indices.contains(rows.lowerBound) {
                    browser.visibleScrollAnchor = ordered[rows.lowerBound].id
                }
            }
            Group {
                if grid.masonry {
                    let position: (BrowserItem.ID) -> Int? = { id in
                        if let window {
                            return window.index(of: id) ?? browser.selectedRows.first { $0.value.id == id }?.key
                        }
                        return ordered.firstIndex { $0.id == id }
                    }
                    let contentID = MasonryContentID(
                        listingID: ObjectIdentifier(browser.listing),
                        snapshotRevision: window == nil ? browser.listing.snapshotRevision : 0,
                        windowID: window?.id,
                        sortSpec: browser.itemSortSpec,
                        groupSpec: browser.groupSpec,
                        collapsedGroups: browser.collapsedGroupPaths,
                        filterQuery: browser.filterQuery,
                        isQuickFind: browser.isQuickFind,
                        filterOptions: browser.filterOptions,
                        showsHidden: browser.showsHiddenItems,
                        tagFilterKeys: browser.currentTagFilterKeys,
                        flatOptions: browser.flatOptions,
                        total: total
                    )
                    BrowserMasonry(grid: grid, total: total, flat: browser.flatOptions != nil,
                                   contentID: contentID,
                                   anchor: browser.arrangementAnchor.flatMap(position) ?? window?.initialRow,
                                   reveal: browser.revealID.flatMap(position),
                                   item: { window == nil ? ordered[$0] : window?[$0] }, report: report) { _, item, tile in
                        cell(item, ordered: ordered, tile: tile)
                    }
                    .id(window?.version)
                    .onChange(of: browser.revealID, initial: true) {
                        if browser.revealID != nil {
                            browser.revealID = nil
                            hasFocus = true
                        }
                    }
                } else if grid.gallery {
                    BrowserGallery(item: browser.galleryItem(in: ordered), browser: browser) {
                        LazyHStack(spacing: BrowserGridLayout.gap) {
                            rows(window, groups: groups, ordered: ordered)
                        }
                        .onGeometryChange(for: Range<Int>.self, of: visible, action: report)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: grid.columns, spacing: BrowserGridLayout.gap) {
                            rows(window, groups: groups, ordered: ordered)
                        }
                        .onGeometryChange(for: Range<Int>.self, of: visible, action: report)
                        .padding(BrowserGridLayout.inset)
                    }
                }
            }
            .background(.background)
            .focusable()
            .focusEffectDisabled()
            .focused($hasFocus)
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { key in
                guard browser.nameEdit == nil else { return .ignored }
                let step: Int
                switch key.key {
                case .upArrow: step = -grid.count
                case .downArrow: step = grid.count
                case .leftArrow: step = -1
                default: step = 1
                }
                let focus = window != nil ? browser.focusedRow : ordered.firstIndex { $0.id == browser.focusedID }
                let next = focus.map { $0 + step } ?? 0
                guard (0..<(window?.total ?? ordered.count)).contains(next),
                      let item = window == nil ? ordered[next] : window?[next] else { return .handled }
                choose(item, ordered: ordered, extend: key.modifiers.contains(.shift))
                browser.revealID = item.id
                return .handled
            }
            .onChange(of: browser.currentLocation) { rangeAnchor = nil }
            .onChange(of: window?.version) { rangeAnchor = nil }
        }
    }

    @ViewBuilder
    private func rows(_ window: DirectoryWindow?, groups: [GroupedBrowserRow]?, ordered: [BrowserItem]) -> some View {
        if let window {
            ForEach(0..<window.total, id: \.self) { index in
                Group {
                    if let item = window[index] {
                        cell(item, ordered: ordered)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: grid.cellWidth, height: grid.height)
                .id(Row.position(index))
            }
        } else if !grid.gallery, let groups, let snapshot {
            ForEach(groups) { row in
                if case let .header(node, collapsed, depth) = row {
                    Section {
                        if !collapsed && node.children.isEmpty {
                            cells(node.items, ordered: ordered)
                        }
                    } header: {
                        GroupHeaderRow(browser: browser, node: node, isCollapsed: collapsed, depth: depth,
                                       selectionState: browser.groupSelectionState(for: node.path, in: snapshot),
                                       snapshot: snapshot)
                    }
                }
            }
        } else {
            cells(ordered, ordered: ordered)
        }
    }

    private func cells(_ items: [BrowserItem], ordered: [BrowserItem]) -> some View {
        ForEach(items) { item in
            cell(item, ordered: ordered).id(Row.resource(item.id))
        }
    }

    private func cell(_ item: BrowserItem, ordered: [BrowserItem], tile: MasonryTile? = nil) -> some View {
        let location = browser.currentLocation
        let selected = browser.isSelected(item.id)
        let focused = hasFocus && browser.focusedID == item.id
        let shape = RoundedRectangle(cornerRadius: 6)
        let label = item.flatOrigin.map { item.name + " · " + $0.label } ?? item.name
        return BrowserGridLabel(item: item, title: title(item), grid: grid, browser: browser, tile: tile)
            .padding(.leading, grid.compact && browser.selectionMode.separatesFocus ? 22 : 0)
            .padding(.horizontal, 6)
            .frame(width: grid.cellWidth, height: tile?.height ?? grid.height)
            .background(.tint.opacity(selected ? 0.2 : 0), in: shape)
            .overlay {
                if focused || selected {
                    shape.strokeBorder(focused ? Color.accentColor : .secondary.opacity(0.45), lineWidth: focused ? 2 : 1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if item.kind == .directory, NSApp.currentEvent?.modifierFlags.opensDirectoryTab == true,
                   layout?.openDirectoryTab(item: item, in: browser) == true { return }
                choose(item, ordered: ordered, toggle: input.togglingSelection, extend: input.extendingSelection)
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                BrowserOpen.shared.activate(item, in: browser, from: location,
                                            preservingSelection: input.togglingSelection || input.extendingSelection)
            })
            .accessibilityElement(children: browser.nameEdit?.item?.id == item.id ? .contain : .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier("gridItem." + item.name)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { choose(item, ordered: ordered) }
            .help(label)
            .overlay(alignment: grid.compact ? .leading : .topLeading) {
                if browser.selectionMode == .checkbox {
                    Toggle("勾选 " + item.name, isOn: Binding(
                        get: { selected },
                        set: { browser.setChecked($0, for: item.id); hasFocus = true }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .padding(5)
                    .accessibilityIdentifier("checkItem." + item.name)
                } else if browser.selectionMode == .professional {
                    Image(systemName: selected ? FolioVisualStyle.selectionSymbol : "circle")
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
            // Position-based layouts may reuse a slot between presses. Keep
            // the recognizer only while its resource and original address match.
            .id(ActivationIdentity(item, in: location))
            .anchorPreference(key: FileGridBounds.self, value: .bounds) { [(item, $0)] }
    }

    private func choose(_ item: BrowserItem, ordered: [BrowserItem], toggle: Bool = false, extend: Bool = false) {
        hasFocus = true
        if !extend { rangeAnchor = item.id }
        else if rangeAnchor == nil { rangeAnchor = browser.focusedID }
        browser.selectGridItem(item, in: ordered, toggle: toggle, anchor: extend ? rangeAnchor : nil)
    }
}
