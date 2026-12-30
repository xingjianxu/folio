import SwiftUI

struct BrowserMapView: View {
    let browser: BrowserState
    let items: [BrowserItem]
    var search: SearchResultDisplay?
    var locate: ((BrowserItem) -> Void)?

    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @State private var photos: [BrowserItem.ID: FileCoordinate] = [:]
    @State private var loaded: LiveInspectorAttributes.Selection?
    @State private var group: Set<BrowserItem.ID> = []
    @State private var searchSelection: Set<BrowserItem.ID> = []
    @State private var unavailable = FolioConfiguration.isTesting
        && ProcessInfo.processInfo.arguments.contains("--test-map-unavailable")
    @State private var failedReveal = false

    var body: some View {
        let project = search == nil ? browser.collectionID.map { AttributeScope.collectionMember(collectionID: $0) } : nil
        LiveResultAttributes(browser: browser, rows: items, project: project) { session, selection, loading, _ in
            let attributes = BrowserMap.attributes(items: items, session: session, project: project)
            let model = BrowserMap(items: items, attributes: attributes, photos: loaded == selection ? photos : [:])
            content(model, loading: loading || loaded != selection)
                .task(id: selection) {
                    loaded = nil
                    photos = [:]
                    group = []
                    searchSelection = []
                    #if os(macOS)
                    guard let selection, let context = browser.localFiles?.context else { return }
                    var positions = [BrowserItem.ID: FileCoordinate]()
                    for item in items {
                        guard !Task.isCancelled else { return }
                        positions[item.id] = await FileCoordinate.photo(item, context: context)
                    }
                    guard !Task.isCancelled else { return }
                    photos = positions
                    loaded = selection
                    #endif
                }
        }
        .alert("原位置不可用", isPresented: $failedReveal) { Button("好", role: .cancel) {} }
    }

    private func content(_ model: BrowserMap, loading: Bool) -> some View {
        let selected = search == nil ? Set(items.filter { browser.isSelected($0.id) }.map(\.id)) : searchSelection
        let active = group.intersection(model.coordinates.keys)
        return VStack(spacing: 0) {
            HStack {
                if loading {
                    ProgressView().controlSize(.small)
                    Text("正在读取位置…")
                } else {
                    Text("\(model.pins.count) 处 · \(model.located.count) 项 · \(items.count - model.located.count) 项无位置")
                        .accessibilityIdentifier("mapSummary")
                }
                Spacer(minLength: 0)
                if !active.isEmpty {
                    Button("显示全部") { group = [] }.accessibilityIdentifier("mapShowAll")
                }
                Button("返回列表", systemImage: "list.bullet") {
                    if let search { search.viewKind = .list } else { browser.viewKind = .list }
                }
                .accessibilityIdentifier("mapList")
            }
            .font(.callout).lineLimit(1).controlSize(.small).padding(6).background(.bar)
            if model.pins.isEmpty {
                if loading {
                    Spacer()
                } else {
                    ContentUnavailableView("没有可用位置", systemImage: "mappin.slash",
                                           description: Text("可显示图片的 GPS 信息或“纬度”和“经度”数值属性。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("mapEmpty")
                }
            } else {
                #if os(macOS)
                FileLocationMap(pins: model.pins, selected: selected) { ids in
                    group = ids
                    select(ids, in: model)
                } failed: {
                    unavailable = true
                }
                .overlay(alignment: .topLeading) {
                    if unavailable {
                        Label("底图不可用", systemImage: "map")
                            .font(.callout).padding(6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            .padding(8).allowsHitTesting(false)
                            .accessibilityIdentifier("mapUnavailable")
                    }
                }
                #else
                Text("地图不可用")
                #endif
                Divider()
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(model.located.filter { active.isEmpty || active.contains($0.id) }) { item in
                            card(item, model: model, selected: selected.contains(item.id))
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(height: 64)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card(_ item: BrowserItem, model: BrowserMap, selected: Bool) -> some View {
        let label = model.coordinates[item.id]?.label ?? ""
        return HStack(spacing: 4) {
            Button {
                select([item.id], in: model)
            } label: {
                HStack(spacing: 6) {
                    #if os(macOS)
                    LocalThumbnailView(item: item, context: browser.localFiles?.context, points: 32)
                    #endif
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.name).renamable(item, in: browser).lineLimit(1).truncationMode(.middle)
                        Text(label).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(width: 152, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("mapFile." + item.name)
            .accessibilityLabel(item.name).accessibilityValue(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button("前往原位置", systemImage: "arrow.up.forward.app") {
                if let locate {
                    locate(item)
                } else {
                    select([item.id], in: model)
                    if browser.collectionID != nil {
                        guard let resource = item.resource, browser.locateReferencedResource(resource) else {
                            failedReveal = true
                            return
                        }
                    } else {
                        browser.revealID = item.id
                    }
                    browser.viewKind = .list
                }
            }
            .buttonStyle(.borderless).labelStyle(.iconOnly).help("前往原位置")
            .accessibilityIdentifier("mapReveal." + item.name)
        }
        .padding(6)
        .background(Color.accentColor.opacity(selected ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
    }

    private func select(_ ids: Set<BrowserItem.ID>, in model: BrowserMap) {
        guard let first = model.located.first(where: { ids.contains($0.id) }) else { return }
        if search != nil {
            searchSelection = ids
        } else {
            if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
            if browser.selectionMode.separatesFocus {
                browser.focusRow(first.id)
            } else {
                browser.select(ids, focus: first.id)
            }
        }
    }
}
