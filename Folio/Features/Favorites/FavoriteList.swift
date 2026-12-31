import SwiftUI

enum FavoriteSurface: String {
    case sidebar = "row"
    case toolbar
}

struct FavoriteList: View {
    let browser: BrowserState
    let store: FavoriteStore
    let space: SpaceConfiguration
    var surface: FavoriteSurface = .sidebar

    @Environment(FavoritePresentation.self) private var presentation
    @Environment(CommandPresentation.self) private var commands

    @State private var expanded = true
    @State private var collapsed: Set<UUID> = []
    @State private var creatingGroup = false
    @State private var groupParent: UUID?
    @State private var groupName = ""

    var body: some View {
        let rows = store.rows(collapsed: collapsed, space: space)
        Group {
            if surface == .toolbar {
                if !rows.isEmpty {
                    bookmarks(rows)
                        .frame(height: 28)
                        .environment(\.folioRowMetrics, FolioRowMetrics(rowHeight: 26, spacing: 4))
                        .modifier(FavoriteRegion(surface: surface))
                }
            } else {
                verticalList(rows)
                    .modifier(FavoriteRegion(surface: surface))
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
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SidebarDisclosure(title: "收藏夹", isCollapsed: !expanded) {
                    expanded.toggle()
                }
                .accessibilityIdentifier("sidebar.section.favorites")
                Menu("添加收藏", systemImage: "plus") { addActions(in: nil) }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("添加收藏")
                    .accessibilityIdentifier("favorite.add")
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
            .padding(.bottom, 3)
            .tint(.secondary)
            .modifier(FavoriteDropTarget { drop($0) })
            if expanded {
                if rows.isEmpty {
                    Text("拖入文件夹以收藏")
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
            if entry.parentID == nil { entry.workspaceID = space.newFavoriteWorkspaceID }
            try store.add(entry)
            expanded = true
            if let parent = favorite.parentID { collapsed.remove(parent) }
        } catch {
            presentation.message = "无法添加收藏，请检查存储权限。"
        }
    }

    private func drop(_ drag: FavoriteDrag, into parent: UUID? = nil, before sibling: UUID? = nil) -> Bool {
        do {
            try store.drop(drag, into: parent, before: sibling, space: space)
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
        let status = entry.target.unsupported ? "不支持" : (entry.isUnavailable ? "已失效" : "")
        return Button {
            activate(entry)
        } label: {
            HStack(spacing: 0) {
                if surface == .toolbar, entry.icon == nil, case .location = entry.target {
                    FolioDensityLabel(title: Text(entry.name),
                                      fileIcon: Image(directoryAt: entry.isUnavailable ? nil : entry.target.location))
                } else {
                    FolioDensityLabel(title: entry.name, systemImage: entry.icon ?? entry.target.symbol)
                }
                if group {
                    Image(systemName: collapsed.contains(entry.id) ? "chevron.forward" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else if !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .draggable(FavoriteDrag.favorite(entry.id))
        }
        .buttonStyle(.plain)
        .modifier(FavoriteHover(surface: surface))
        .accessibilityLabel(entry.name)
        .accessibilityValue(group ? (collapsed.contains(entry.id) ? "已折叠" : "已展开") : status)
        .accessibilityIdentifier("favorite.\(surface.rawValue).\(entry.id)")
        .contextMenu { actions(for: entry) }
        .modifier(FavoriteDropTarget { drag in
            group ? drop(drag, into: entry.id) : drop(drag, into: entry.parentID, before: entry.id)
        })
    }

    private func setWorkspaceOnly(_ local: Bool, for entry: Favorite) {
        guard var current = store.entries.first(where: { $0.id == entry.id }),
              current.parentID == nil, space.includesFavorite(root: current) else { return }
        current.workspaceID = local ? space.id : nil
        do { try store.update(current) }
        catch { presentation.message = "无法保存收藏，请重试。" }
    }

    @ViewBuilder
    private func actions(for entry: Favorite) -> some View {
        if entry.target == .group {
            addActions(in: entry.id)
            Divider()
        }
        if entry.parentID == nil, space.favoriteScope == .combined {
            Toggle("仅在当前工作空间显示", isOn: Binding(
                get: { entry.workspaceID != nil },
                set: { setWorkspaceOnly($0, for: entry) }
            ))
            Divider()
        }
        let siblings = store.children(of: entry.parentID).filter {
            entry.parentID != nil || space.includesFavorite(root: $0)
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

private struct FavoriteHover: ViewModifier {
    let surface: FavoriteSurface
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    func body(content: Content) -> some View {
        switch surface {
        case .sidebar:
            content
        case .toolbar:
            content
                .background {
                    if hovering {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.primary.opacity(colorScheme == .dark ? 0.135 : 0.085))
                    }
                }
                .onHover { hovering = $0 }
                .onDisappear { hovering = false }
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

/// Track the real SwiftUI controls without placing a native hit target over them.
private struct FavoriteRegion: ViewModifier {
    let surface: FavoriteSurface
    @Environment(FavoritePresentation.self) private var presentation

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside { presentation.pointerInside.insert(surface) }
                else { presentation.pointerInside.remove(surface) }
            }
            .onDisappear { presentation.pointerInside.remove(surface) }
    }
}
