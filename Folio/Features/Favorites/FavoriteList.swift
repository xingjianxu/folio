import SwiftUI

struct FavoriteList: View {
    let browser: BrowserState
    let store: FavoriteStore
    let space: SpaceConfiguration
    var placement: Favorite.Placement = .sidebar

    @Environment(FavoritePresentation.self) private var presentation
    @Environment(CommandPresentation.self) private var commands

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var expanded = true
    @State private var collapsed: Set<UUID> = []
    @State private var creatingGroup = false
    @State private var groupParent: UUID?
    @State private var groupName = ""

    var body: some View {
        let rows = store.rows(at: placement, collapsed: collapsed, space: space)
        Group {
            if placement == .toolbar {
                if !rows.isEmpty {
                    bookmarks(rows)
                        .frame(height: 28)
                        .environment(\.folioRowMetrics, FolioRowMetrics(rowHeight: 26, spacing: 4))
                        .modifier(FavoriteRegion(placement: placement))
                }
            } else {
                verticalList(rows)
                    .modifier(FavoriteRegion(placement: placement))
            }
        }
        .alert("新建收藏分组", isPresented: $creatingGroup) {
            TextField("分组名称", text: $groupName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                add(Favorite(.group, name: trimmedName, in: groupParent))
            }
            .disabled(trimmedName.isEmpty)
        }
    }

    private func bookmarks(_ rows: [FavoriteStore.Row]) -> some View {
        let items = HStack(spacing: 4) {
            ForEach(rows) { row in
                entryView(row.entry)
                    .frame(maxWidth: 172)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(row.entry.name)
            }
        }
        return ViewThatFits(in: .horizontal) {
            items.fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 2) {
                ScrollView(.horizontal) { items }
                    .scrollIndicators(.hidden)
                    .mask {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 12)
                        }
                    }
                Menu("全部书签", systemImage: "chevron.right.2") {
                    ForEach(rows) { row in
                        Button(row.entry.name, systemImage: row.entry.icon ?? row.entry.target.symbol) {
                            activate(row.entry)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .labelStyle(.iconOnly)
                .menuIndicator(.hidden)
                .frame(width: 22)
                .help("全部书签")
                .accessibilityIdentifier("favorite.overflow")
            }
        }
    }

    private func verticalList(_ rows: [FavoriteStore.Row]) -> some View {
        VStack(alignment: .leading, spacing: placement == .sidebar ? 0 : FolioVisualStyle.Spacing.small) {
            HStack {
                SidebarDisclosure(title: placement == .floating ? "快速收藏" : "收藏夹", isCollapsed: !expanded) {
                    expanded.toggle()
                }
                .accessibilityIdentifier(placement == .floating ? "favorite.quick" : "sidebar.section.favorites")
                Menu("添加收藏", systemImage: "plus") { addActions(in: nil) }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("添加收藏")
                    .accessibilityIdentifier(placement == .floating ? "favorite.quick.add" : "favorite.add")
                if placement == .floating {
                    Button("关闭快速收藏", systemImage: "xmark.circle.fill") { presentation.showsQuick = false }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
            .padding(.bottom, placement == .sidebar ? 3 : 0)
            .tint(.secondary)
            .modifier(FavoriteDropTarget { drop($0) })
            if expanded {
                if rows.isEmpty {
                    Text(placement == .floating ? "在收藏的右键菜单中勾选「显示在快速收藏」，或在这里添加收藏。" : "拖入文件夹以收藏")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .modifier(FavoriteDropTarget { drop($0) })
                }
                ForEach(rows) { row in
                    entryView(row.entry)
                        .padding(.leading, CGFloat(min(row.depth, 4)) * 8)
                }
            }
        }
    }

    private var trimmedName: String { groupName.trimmingCharacters(in: .whitespacesAndNewlines) }

    @ViewBuilder
    private func addActions(in parent: UUID?) -> some View {
        Button("收藏当前目录") {
            guard let directory = browser.directory, let resource = directory.resource,
                  let reference = try? SavedResource(resource) else { return }
            _ = drop(.directory(reference, name: directory.name), into: parent)
        }
        .disabled(browser.directory?.resource == nil)
        if let directory = browser.directory, directory.location.collectionID != nil {
            Button("收藏当前集合") {
                add(Favorite(.collection(directory.location, viewID: nil), name: directory.name, in: parent))
            }
        }
        if let views = BrowserViews(browser: browser), let active = views.active, views.available,
           let directory = browser.directory {
            Button("收藏当前命名视图") {
                if directory.location.collectionID != nil {
                    add(Favorite(.collection(directory.location, viewID: active.id), name: active.name, in: parent))
                } else if let resource = directory.resource, let reference = try? SavedResource(resource) {
                    add(Favorite(.directoryView(reference, active.id), name: active.name, in: parent))
                }
            }
        }
        if let source = browser.localFiles?.context.source {
            let searches = SavedViewStore.shared.searches(for: source)
            if !searches.isEmpty {
                Menu("收藏已存搜索") {
                    ForEach(searches) { search in
                        Button(search.name) {
                            add(Favorite(.search(search.id, viewID: nil), name: search.name, in: parent))
                        }
                        ForEach(SavedViewStore.shared.namedViews(for: .search(search.id))) { view in
                            Button(search.name + " · " + view.name) {
                                add(Favorite(.search(search.id, viewID: view.id), name: view.name, in: parent))
                            }
                        }
                    }
                }
            }
        }
        Divider()
        Button("新建分组…") {
            groupParent = parent
            groupName = ""
            creatingGroup = true
        }
    }

    private func add(_ favorite: Favorite) {
        do {
            var entry = favorite
            if entry.parentID == nil {
                entry.workspaceID = space.newFavoriteWorkspaceID
                entry.placements = [placement]
            }
            try store.add(entry)
            expanded = true
            if let parent = favorite.parentID { collapsed.remove(parent) }
        } catch {
            presentation.message = "无法添加收藏，请检查存储权限。"
        }
    }

    private func drop(_ drag: FavoriteDrag, into parent: UUID? = nil, before sibling: UUID? = nil) -> Bool {
        do {
            try store.drop(drag, into: parent, before: sibling, space: space, placement: placement)
            expanded = true
            if let parent { collapsed.remove(parent) }
            return true
        } catch FavoriteStore.Failure.invalidTree {
            presentation.message = "不能将分组移入其自身或子分组。"
        } catch {
            presentation.message = "无法保存收藏，请重试。"
        }
        return false
    }

    private func activate(_ entry: Favorite) {
        if entry.target == .group {
            if collapsed.contains(entry.id) { collapsed.remove(entry.id) }
            else { collapsed.insert(entry.id) }
        } else {
            presentation.open(entry, in: browser, space: space, store: store, commands: commands)
        }
    }

    private func entryView(_ entry: Favorite) -> some View {
        let group = entry.target == .group
        let selected = !entry.isUnavailable && isCurrent(entry.target)
        let status = entry.isUnavailable ? "已失效" : selected ? "已选中" : ""
        return Button {
            activate(entry)
        } label: {
            HStack(spacing: 0) {
                if placement != .sidebar, entry.icon == nil, case .location = entry.target {
                    FolioDensityLabel(title: Text(entry.name),
                                      fileIcon: Image(directoryAt: entry.isUnavailable ? nil : entry.target.location))
                } else {
                    FolioDensityLabel(title: entry.name, systemImage: entry.icon ?? entry.target.symbol)
                }
                if group {
                    Image(systemName: collapsed.contains(entry.id) ? "chevron.forward" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else if entry.isUnavailable {
                    Text("已失效").font(.caption).foregroundStyle(.secondary)
                } else if selected && placement != .sidebar {
                    Image(systemName: "checkmark").font(.caption.bold())
                }
            }
            .contentShape(Rectangle())
            .draggable(FavoriteDrag.favorite(entry.id))
        }
        .buttonStyle(.plain)
        .modifier(FolioSelectionStyle(
            isSelected: selected, isFocused: false,
            boundaries: .init(contrast: contrast, reduceTransparency: reduceTransparency)
        ))
        .overlay { if selected && placement == .sidebar { SidebarSelectionOutline() } }
        .accessibilityLabel(entry.name)
        .accessibilityValue(group ? (collapsed.contains(entry.id) ? "已折叠" : "已展开") : status)
        .accessibilityIdentifier("favorite.\(placement == .sidebar ? "row" : placement.rawValue).\(entry.id)")
        .contextMenu { actions(for: entry) }
        .modifier(FavoriteDropTarget { drag in
            group ? drop(drag, into: entry.id) : drop(drag, into: entry.parentID, before: entry.id)
        })
    }

    private func isCurrent(_ target: Favorite.Target) -> Bool {
        if let id = target.viewID, id != browser.namedViewID { return false }
        switch target {
        case .directoryView(let reference, _), .location(let reference):
            return browser.directory?.resource.map(reference.matches) == true
        case .collection(let location, _):
            return browser.currentLocation == location
        default: return false
        }
    }

    private func edit(_ entry: Favorite, _ update: (inout Favorite) -> Void) {
        guard var current = store.entries.first(where: { $0.id == entry.id }),
              current.parentID == nil, space.includesFavorite(root: current) else { return }
        update(&current)
        guard !current.placements.isEmpty else { return }
        do { try store.update(current) }
        catch { presentation.message = "无法保存收藏，请重试。" }
    }

    @ViewBuilder
    private func actions(for entry: Favorite) -> some View {
        if entry.target == .group {
            addActions(in: entry.id)
            Divider()
        }
        if entry.parentID == nil {
            ForEach(Favorite.Placement.allCases, id: \.self) { target in
                Toggle(target.label, isOn: Binding(
                    get: { entry.placements.contains(target) },
                    set: { show in
                        edit(entry) { updated in
                            if show { updated.placements.insert(target) }
                            else { updated.placements.remove(target) }
                        }
                    }
                ))
                .disabled(entry.placements == [target])
            }
            if space.favoriteScope == .combined {
                Toggle("仅在当前工作空间显示", isOn: Binding(
                    get: { entry.workspaceID != nil },
                    set: { local in edit(entry) { $0.workspaceID = local ? space.id : nil } }
                ))
            }
            Divider()
        }
        let siblings = store.children(of: entry.parentID).filter {
            entry.parentID != nil || ($0.placements.contains(placement) && space.includesFavorite(root: $0))
        }
        if let index = siblings.firstIndex(of: entry) {
            if index > 0 {
                Button("上移") {
                    _ = drop(.favorite(entry.id), into: entry.parentID, before: siblings[index - 1].id)
                }
            }
            if index + 1 < siblings.count {
                Button("下移") {
                    _ = drop(.favorite(entry.id), into: entry.parentID,
                             before: siblings.dropFirst(index + 2).first?.id)
                }
            }
        }
        Button("从收藏夹移除") {
            do { try store.remove(entry.id) }
            catch { presentation.message = "无法移除此收藏，请重试。" }
        }
    }
}

private struct FavoriteDropTarget: ViewModifier {
    let accept: (FavoriteDrag) -> Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background(.tint.opacity(targeted ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 6))
            .dropDestination(for: FavoriteDrag.self) { items, _ in
                guard items.count == 1, let item = items.first else { return false }
                return accept(item)
            } isTargeted: { targeted = $0 }
    }
}

private extension Favorite.Placement {
    var label: String {
        switch self {
        case .sidebar: "显示在侧边栏"
        case .toolbar: "显示在标题栏"
        case .floating: "显示在快速收藏"
        }
    }
}

/// Track the real SwiftUI controls without placing a native hit target over them.
private struct FavoriteRegion: ViewModifier {
    let placement: Favorite.Placement
    @Environment(FavoritePresentation.self) private var presentation

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside { presentation.pointerInside.insert(placement) }
                else { presentation.pointerInside.remove(placement) }
            }
            .onDisappear { presentation.pointerInside.remove(placement) }
    }
}
