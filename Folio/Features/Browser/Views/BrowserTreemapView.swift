import SwiftUI

struct BrowserTreemapView: View {
    let browser: BrowserState
    let items: [BrowserItem]
    var search: SearchResultDisplay?
    var locate: ((BrowserItem) -> Void)?

    @Environment(PaneLayout.self) private var layout: PaneLayout?

    private struct Scan: Equatable {
        let generation: UUID
        let folders: [BrowserLocation]
        let policies: [String: Int]
    }

    var body: some View {
        let sizes = browser.directorySizes
        let model = BrowserTreemap(items: items, sizes: sizes)
        let scan = Scan(generation: sizes.generation, folders: items.compactMap(\.destination),
                        policies: DirectorySizePolicies.shared.savedPolicies)
        VStack(spacing: 0) {
            HStack {
                let paged = search == nil && (browser.directory?.window?.total ?? 0) > DirectoryWindow.selectionLimit
                let title = (paged ? "本页逻辑大小" : "逻辑大小") + " · " + model.summary.sizeDescription
                Text(title)
                    .lineLimit(2)
                    .help(title)
                    .accessibilityIdentifier("treemapSummary")
                Spacer(minLength: 0)
                if browser.sizeClient != nil,
                   let source = items.first?.resource?.id.source ?? browser.currentLocation?.fileLocation?.source {
                    DirectorySizePolicyMenu(source: source)
                        .accessibilityIdentifier("treemapSizeSettings")
                }
                Button("返回列表", systemImage: "list.bullet") {
                    if let search { search.viewKind = .list } else { browser.viewKind = .list }
                }
                .controlSize(.small)
                .accessibilityIdentifier("treemapList")
            }
            .font(.callout).padding(6).background(.bar)
            if (search != nil || browser.collectionID != nil), !scan.folders.isEmpty {
                Text("各项分别统计，父目录与子项的大小可能重叠。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { bounds in
                let wide = bounds.size.width >= 600
                let hasTiles = (model.entries.first?.bytes ?? 0) > 0
                let stack = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                stack {
                    if hasTiles {
                        chart(model).padding(6)
                        Divider()
                    } else {
                        Text(items.isEmpty ? "没有匹配的项目" : "没有已知大小大于零的项目")
                            .font(.callout).foregroundStyle(.secondary).padding(8)
                    }
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(model.entries) { entry in
                                row(entry.item)
                            }
                        }
                        .padding(4)
                    }
                    .frame(width: wide && hasTiles ? 232 : nil,
                           height: !wide && hasTiles ? min(122, bounds.size.height * 0.42) : nil)
                }
            }
        }
        .task(id: scan) {
            // Visible detail rows share in-flight requests with this scan.
            // Walk off-screen rows serially instead of starting a scan per tile.
            guard let client = browser.sizeClient else { return }
            for location in scan.folders {
                guard !Task.isCancelled, let source = location.fileLocation?.source else { return }
                await sizes.measure(location, using: client, policy: DirectorySizePolicies.shared[source])?.value
            }
        }
    }

    private func chart(_ model: BrowserTreemap) -> some View {
        GeometryReader { bounds in
            ForEach(model.tiles(in: bounds.size)) { tile in
                let item = tile.entry.item
                let rect = tile.rect
                let size = tile.entry.bytes?.formatted(.byteCount(style: .file)) ?? ""
                Button {
                    activate(item)
                } label: {
                    Rectangle()
                        .fill(color(item).opacity(isSelected(item) ? 0.5 : 0.2))
                        .overlay {
                            if rect.width >= 54, rect.height >= 24 {
                                VStack(spacing: 3) {
                                    Label {
                                        Text(verbatim: item.name)
                                    } icon: {
                                        Image(item: item).fileIconSize(14)
                                    }
                                    .font(.callout.weight(.medium)).truncationMode(.middle)
                                    if rect.height >= 46 {
                                        Text(size).font(.caption.monospacedDigit())
                                    }
                                }
                                .lineLimit(1)
                                .padding(4)
                            }
                        }
                        .overlay {
                            Rectangle().strokeBorder(isSelected(item) ? Color.accentColor : .primary.opacity(0.12),
                                                     lineWidth: isSelected(item) ? 2 : 0.5)
                        }
                        .frame(width: rect.width, height: rect.height)
                        .clipped()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.name + " · " + size)
                .accessibilityLabel(item.name)
                .accessibilityValue(size)
                .accessibilityIdentifier("treemapTile." + item.name)
                .position(x: rect.midX, y: rect.midY)
            }
        }
    }

    private func row(_ item: BrowserItem) -> some View {
        HStack(spacing: 6) {
            Button {
                if let locate { locate(item) } else { select(item) }
            } label: {
                HStack(spacing: 5) {
                    Image(item: item).fileIconSize().foregroundStyle(color(item))
                    Text(verbatim: item.name).renamable(item, in: browser).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.name)
            .accessibilityIdentifier("treemapRow." + item.name)
            .accessibilityAddTraits(isSelected(item) ? .isSelected : [])
            if let folder = item.destination, browser.sizeClient != nil {
                DirectorySizeMenu(browser: browser, location: folder, name: item.name)
                    .frame(width: 76)
            } else {
                Text(item.byteCount == nil ? "大小未知" : item.byteCount == 0 ? "0 字节" : item.sizeLabel)
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            if locate == nil, item.destination != nil {
                Button("进入" + item.name, systemImage: "chevron.right") {
                    enter(item)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .disabled(item.resource?.capabilities.list != true)
                .accessibilityIdentifier("treemapEnter." + item.name)
            }
        }
        .font(.callout)
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(Color.accentColor.opacity(isSelected(item) ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 5))
    }

    private func isSelected(_ item: BrowserItem) -> Bool {
        search == nil && browser.isSelected(item.id)
    }

    private func color(_ item: BrowserItem) -> Color {
        item.kind == .directory ? .blue : .teal
    }

    private func activate(_ item: BrowserItem) {
        if let locate {
            locate(item)
        } else if item.destination != nil, item.resource?.capabilities.list == true {
            enter(item)
        } else {
            select(item)
        }
    }

    private func enter(_ item: BrowserItem) {
        guard browser.requestID == nil || browser.isRefreshingCurrentDirectory,
              let destination = item.destination, let resource = item.resource, resource.capabilities.list,
              let expected = try? SavedResource(resource) else { return }
        if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
        browser.navigate(to: destination, expecting: expected)
    }

    private func select(_ item: BrowserItem) {
        guard browser.requestID == nil else { return }
        if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
        browser.focusRow(item.id)
    }
}
