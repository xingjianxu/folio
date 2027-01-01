import SwiftUI

/// Include the resource identity as well as the address. Replacing a folder at
/// the same path, or selecting it via another parent, starts a different read.
struct BrowserColumnLink: Equatable {
    let parent: BrowserLocation
    let id: BrowserItem.ID
    let name: String
    let destination: BrowserLocation
    let reference: SavedResource?
    let showsHidden: Bool
    let sort: SortSpec

    init?(_ browser: BrowserState, items: [BrowserItem]) {
        guard let location = browser.currentLocation, browser.requestID == nil,
              let focus = browser.focusedID,
              browser.failedLocation == nil, browser.filterError == nil,
              browser.selectionMode.separatesFocus || browser.selectedIDs.count == 1,
              let item = items.first(where: { $0.id == focus }),
              item.kind == .directory else { return nil }
        if browser.isLive {
            guard let target = item.destination, let resource = item.resource, resource.capabilities.list,
                  target.fileLocation?.source == location.fileLocation?.source,
                  target.fileLocation?.address.local.kind == .directory,
                  let expected = try? SavedResource(resource) else { return nil }
            destination = target
            reference = expected
        } else {
            guard let place = SampleDirectorySource.places.first(where: {
                $0.parent == location && item.id == "folder-\($0.location.id)"
            }) else { return nil }
            destination = place.location
            reference = nil
        }
        parent = location
        id = item.id
        name = item.name
        showsHidden = browser.showsHiddenItems
        sort = browser.sortSpec
    }
}

struct BrowserColumnPath {
    struct Level: Identifiable {
        let link: BrowserColumnLink
        let state: BrowserState
        let reference: SavedResource?
        var id: ObjectIdentifier { ObjectIdentifier(state) }

        var matchesDirectory: Bool {
            guard let reference else { return true }
            guard let resource = state.directory?.resource else { return false }
            return reference.matches(resource) && resource.capabilities.list
        }
    }

    private(set) var ancestors: [Level] = []
    private(set) var child: Level?

    mutating func update(_ browser: BrowserState, link: BrowserColumnLink?) {
        if ancestors.last?.link.destination != browser.currentLocation {
            ancestors.removeAll()
        }
        guard child?.link != link else { return }
        // Each branch owns a different state object and view task. Even a
        // non-cooperative late response can only update its discarded object.
        child = link.map { link in
            let state = BrowserState(columnOf: browser, loading: link.destination, expected: link.reference,
                                     viewKind: .columns)
            return Level(link: link, state: state, reference: link.reference)
        }
    }

    mutating func choose(_ item: BrowserItem, in level: Level, browser: BrowserState) {
        let column = level.state
        guard browser.requestID == nil, column.requestID == nil, column.failedLocation == nil,
              level.matchesDirectory,
              let current = column.visibleItems.first(where: { $0.id == item.id }),
              current.resource?.id == item.resource?.id,
              current.resource?.address == item.resource?.address else { return }
        if level.id == child?.id {
            guard column.currentLocation == level.link.destination,
                  BrowserColumnLink(browser, items: browser.visibleItems) == level.link else { return }
            let reference = browser.directory?.resource.flatMap { try? SavedResource($0) }
            let state = BrowserState(columnOf: browser, viewKind: .columns)
            ancestors.append(Level(link: level.link, state: state, reference: reference))
        } else {
            guard let index = ancestors.firstIndex(where: { $0.id == level.id }),
                  ancestors.last?.link.destination == browser.currentLocation,
                  column.currentLocation == level.link.parent else { return }
            ancestors.removeSubrange(index...)
        }
        child = nil
        browser.activateColumn(column, item: current)
    }
}

struct BrowserColumns: View {
    let browser: BrowserState
    let items: [BrowserItem]
    let active: BrowserFileList
    @Environment(TagSession.self) private var tags: TagSession?
    @State private var path = BrowserColumnPath()
    @Environment(PaneState.self) private var pane: PaneState?
    @Environment(SpaceSwitcher.self) private var spaces: SpaceSwitcher?

    var body: some View {
        let link = BrowserColumnLink(browser, items: items)
        let depth = path.ancestors.count
        GeometryReader { bounds in
            let width = max(164, min(274, floor((bounds.size.width - 2) / 3)))
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(path.ancestors) { level in
                            neighbour(level, ancestor: true)
                                .frame(width: width)
                            Divider()
                        }
                        active
                            .id(browser.currentLocation)
                            .frame(width: width)
                            .id(depth)
                        if let child = path.child, child.link == link {
                            Divider()
                            neighbour(child, ancestor: false)
                                .frame(width: width)
                                .id(child.id)
                                .onAppear { proxy.scrollTo(child.id) }
                        }
                    }
                    .frame(height: bounds.size.height)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: depth) { proxy.scrollTo(depth) }
            }
        }
        .onChange(of: link, initial: true) { path.update(browser, link: link) }
        .onChange(of: browser.currentLocation) { path.update(browser, link: link) }
    }

    private func neighbour(_ level: BrowserColumnPath.Level, ancestor: Bool) -> some View {
        let state = level.state
        return VStack(spacing: 0) {
            BrowserColumnTitle(name: state.directory?.name ?? level.link.name)
                .padding(.horizontal, FolioVisualStyle.Spacing.medium)
                .padding(.vertical, FolioVisualStyle.Spacing.small)
                .background(.bar)
            Divider()
            if let error = state.errorMessage {
                Text(error).font(.callout).padding()
                Button("重试", action: state.retryLoad)
                Spacer()
            } else if state.directory == nil {
                ProgressView().controlSize(.small).padding()
                Spacer()
            } else if !level.matchesDirectory {
                Text(DirectoryFailure(.stale).localizedDescription).font(.callout).padding()
                Spacer()
            } else {
                BrowserColumnRows(state: state, highlighted: ancestor ? level.link.id : nil) { item in
                    let previous = browser.currentLocation
                    path.choose(item, in: level, browser: browser)
                    if browser.currentLocation != previous, pane?.selectedTab.permanentBrowser === browser,
                       let space = spaces?.session.space.id, let resource = browser.directory?.resource {
                        browser.localFiles?.context.directoryHistory.record(resource, in: space)
                    }
                }
            }
        }
        .onChange(of: browser.visibility, initial: true) { state.applyVisibility(browser.visibility) }
        .onChange(of: level.id, initial: true) { tags?.attach(state) }
        .task(id: state.requestID) { await state.loadPending() }
        .modifier(BrowserPrefetchTask(browser: state))
        .task(id: state.subscriptionID) { await state.observeDirectory() }
    }
}

private struct BrowserColumnRows: View {
    let state: BrowserState
    let highlighted: BrowserItem.ID?
    let choose: (BrowserItem) -> Void
    @Environment(TagSession.self) private var tags: TagSession?

    var body: some View {
        let rows = state.visibleItems
        let window = state.directory?.window
        let count = window?.total ?? rows.count
        if count == 0 {
            if tags?.activeFilter != nil {
                Text("当前目录没有匹配此标签的项目").foregroundStyle(.secondary).padding()
            } else {
                Text(state.hiddenCount > 0 ? "所有项目均已隐藏" : "此文件夹为空")
                    .foregroundStyle(.secondary).padding()
            }
            Spacer()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { index in
                            Group {
                                if let item = window == nil ? rows[index] : window?[index] {
                                    row(item)
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .onAppear {
                                if window != nil { state.showRows(index..<(index + 1)) }
                            }
                        }
                    }
                    .padding(6)
                }
                .onAppear {
                    if let highlighted, let index = window?.index(of: highlighted)
                        ?? rows.firstIndex(where: { $0.id == highlighted }) {
                        proxy.scrollTo(index)
                    }
                }
            }
        }
    }

    private func row(_ item: BrowserItem) -> some View {
        Button { choose(item) } label: {
            BrowserColumnLabel(item: item, title: Text(verbatim: item.name))
                .padding(.horizontal, 6)
                .frame(minHeight: 24)
                .background(.secondary.opacity(highlighted == item.id ? 0.18 : 0),
                            in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("columnItem." + item.name)
    }
}

struct BrowserColumnTitle: View {
    let name: String
    var active = false

    var body: some View {
        Text(verbatim: name)
            .font(.callout.weight(active ? .semibold : .regular))
            .foregroundStyle(active ? .primary : .secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .help(name)
    }
}

struct BrowserColumnLabel: View {
    let item: BrowserItem
    let title: Text
    var style = RowStyle()
    var browser: BrowserState?

    var body: some View {
        HStack(spacing: 4) {
            FolioDensityLabel(title: style.title(title).renamable(item, in: browser), fileIcon: Image(item: item, style: style))
                .frame(maxWidth: .infinity, alignment: .leading)
            style.badgeImage(for: item)
            if item.kind == .directory {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .help(item.name)
    }
}
