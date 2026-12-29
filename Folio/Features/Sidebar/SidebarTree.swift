import SwiftUI

struct SidebarTree: View {
    let browser: BrowserState
    @Bindable var tree: DirectoryTree
    let proxy: ScrollViewProxy
    let isCollapsed: Bool
    let toggle: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var git = SidebarGitBadges()
    @State private var showsFilter = false
    @FocusState private var filtering: Bool

    private struct BadgeTarget: Equatable {
        let rows: [UUID: BrowserLocation]
        let client: ObjectIdentifier?
        let active: Bool
    }

    private struct Target: Equatable {
        let start: BrowserLocation?
        let location: BrowserLocation?
        let mode: DirectoryTree.Mode
        let lock: UUID?
        let visibility: DirectoryTree.Visibility
    }

    private var target: Target? {
        // Keep the current highlight until the new tab has a real location
        // or its initial read fails. Never scroll to an intermediate nil path.
        if browser.currentLocation == nil, browser.requestID != nil { return nil }
        return Target(start: browser.initialLocation, location: browser.currentLocation,
                      mode: tree.mode, lock: tree.lockedRoot?.id,
                      visibility: .init(showsHiddenItems: browser.showsHiddenItems, settings: browser.visibility))
    }

    var body: some View {
        let rows = isCollapsed ? [] : tree.rows
        let selected = tree.selection(in: rows)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: FolioVisualStyle.Spacing.small) {
                SidebarDisclosure(title: "目录树", isCollapsed: isCollapsed, toggle: toggle)
                    .accessibilityIdentifier("sidebar.section.tree")
                if !isCollapsed { controls(selected) }
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
            .padding(.bottom, 3)
            if !isCollapsed {
                if filterVisible { filterBar }
                branches(rows, selected: selected)
            }
        }
    }

    @ViewBuilder
    private func branches(_ rows: [DirectoryTree.Row], selected: DirectoryTree.Node?) -> some View {
        if rows.isEmpty && !tree.filter.isEmpty {
            Text("没有匹配的目录").foregroundStyle(.secondary)
        }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                SidebarTreeRow(node: row.node, badge: git[row.node.location], selected: row.node === selected,
                               browser: browser, tree: tree)
                    .padding(.leading, CGFloat(min(row.depth, 4)) * 12)
                    .id(row.id)
                    .onAppear { git.visible[row.id] = row.node.location }
                    .onDisappear { git.visible[row.id] = nil }
            }
        }
        .task(id: BadgeTarget(rows: git.visible, client: browser.localFiles.map(ObjectIdentifier.init),
                              active: phase == .active)) {
            guard phase == .active, let localFiles = browser.localFiles, !git.visible.isEmpty else { return }
            // Coalesce lazy row appearances and scrolls. Git index changes can occur
            // outside the active directory, without generating a browser event.
            try? await Task.sleep(for: .milliseconds(180))
            while !Task.isCancelled {
                await git.refresh(using: localFiles)
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .task(id: target) { [target] in
            guard !Task.isCancelled, let target else { return }
            // A settings change must not reopen a path the user folded manually.
            let visibilityOnly = tree.visibility != target.visibility && tree.selectedLocation == target.location
            tree.activePaneChanged(to: target.location)
            if browser.isLive {
                if let start = target.start, let root = start.replacingPath(Data("/".utf8)) {
                    tree.setRoots([start, root])
                    await tree.applyVisibility(target.visibility, using: browser.localFiles)
                    guard !Task.isCancelled else { return }
                }
            } else if tree.roots.isEmpty {
                // Keep the sample shortcuts visible on first launch.
                tree.setRoots([SampleDirectorySource.projects])
                let projects = tree.roots.first
                await projects?.expand()
                await projects?.children.first?.expand()
            }
            if tree.mode == .followActivePane && !visibilityOnly {
                await locate()
            }
        }
    }

    private func locate() async {
        guard let node = await tree.revealActive(using: browser.localFiles), !Task.isCancelled,
              tree.filter.isEmpty else { return }
        proxy.scrollTo(node.id)
    }

    private var filterVisible: Bool { showsFilter || !tree.filter.isEmpty }

    private func clearFilter() {
        filtering = false
        tree.filter = ""
        showsFilter = false
    }

    private var filterBar: some View {
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            TextField("过滤已加载目录", text: $tree.filter)
                .textFieldStyle(.roundedBorder)
                .focused($filtering)
                .focusedValue(\.browserCommandFocus, .text)
                .accessibilityIdentifier("tree.filter")
                .onKeyPress(.escape) {
                    clearFilter()
                    return .handled
                }
            Button("清除并关闭过滤", systemImage: "xmark.circle.fill", action: clearFilter)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("清除并关闭过滤（Esc）")
                .accessibilityIdentifier("tree.clearFilter")
        }
        .controlSize(.small)
        .padding(.bottom, FolioVisualStyle.Spacing.small)
    }

    @ViewBuilder
    private func controls(_ selected: DirectoryTree.Node?) -> some View {
        let follows = tree.mode == .followActivePane
        let locked = tree.lockedRoot != nil
        let canLocate = browser.currentLocation.map { location in
            BreadcrumbPath(location: location).components.contains { part in
                tree.displayedRoots.contains { $0.location == part.location }
            }
        } ?? false
        if !follows {
            Text("独立")
                .font(.caption2.weight(.medium))
                .fixedSize()
                .foregroundStyle(.secondary)
                .accessibilityLabel("独立浏览")
                .help("独立浏览，仅改变树内选中项")
        }
        if let root = tree.lockedRoot {
            Image(systemName: "lock.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityLabel("已锁定根目录 \(root.name)")
                .help("已锁定根目录 \(root.name)")
        }
        Button("定位当前目录", systemImage: "scope") {
            clearFilter()
            Task { await locate() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .tint(.secondary)
        .disabled(!canLocate)
        .help(canLocate ? "定位当前目录" : "当前目录不在树内")
        .accessibilityIdentifier("tree.locate")

        Menu {
            Button(follows ? "独立浏览" : "跟随活跃面板", systemImage: follows ? "arrow.triangle.branch" : "link") {
                tree.setMode(follows ? .independent : .followActivePane)
            }
            .accessibilityIdentifier("tree.mode")
            Button(locked ? "解除根锁定" : "锁定为根", systemImage: locked ? "lock.open" : "lock") {
                tree.lockRoot(locked ? nil : selected)
            }
            .disabled(!locked && selected == nil)
            .accessibilityIdentifier("tree.lock")
            Button(filterVisible ? "清除并关闭过滤" : "过滤目录", systemImage: "line.3.horizontal.decrease.circle") {
                if filterVisible {
                    clearFilter()
                } else {
                    showsFilter = true
                    filtering = true
                }
            }
            .accessibilityIdentifier("tree.toggleFilter")
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .tint(.secondary)
        .help("目录树选项")
        .accessibilityLabel("目录树选项")
        .accessibilityIdentifier("tree.options")
    }
}

private struct SidebarTreeRow: View {
    let node: DirectoryTree.Node
    let badge: SidebarGitBadge?
    let selected: Bool
    let browser: BrowserState
    let tree: DirectoryTree

    @Environment(\.folioRowMetrics) private var metrics
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    private var openShortcut: MenuShortcut? {
        guard let shortcuts = MenuShortcuts.current, shortcuts.context.browser === browser else { return nil }
        // Roots navigate by location, loaded children also check resource identity.
        guard let objectID = node.objectID else {
            return shortcuts.context.parent == node.location ? shortcuts.hint(for: .parent) : nil
        }
        guard let item = shortcuts.openDirectory, item.resource?.id.objectID == objectID,
              item.destination == node.location else { return nil }
        return shortcuts.hint(for: .open)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if node.isExpanded {
                    node.collapse()
                } else {
                    Task { await node.expand(using: browser.localFiles) }
                }
            } label: {
                Image(systemName: node.isExpanded ? "chevron.down" : "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .frame(width: 16, height: min(24, metrics.rowHeight))
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel((node.isExpanded ? "折叠" : "展开") + node.name)
            .accessibilityIdentifier("tree.expand.\(node.location.id)")
            .opacity(tree.filter.isEmpty ? 1 : 0)
            .disabled(!tree.filter.isEmpty)
            .accessibilityHidden(!tree.filter.isEmpty)
            .onHover { hovering = $0 }
            .task(id: hovering) {
                guard hovering, !node.isExpanded else { return }
                try? await Task.sleep(for: .milliseconds(650))
                if !Task.isCancelled, tree.filter.isEmpty { await node.expand(using: browser.localFiles) }
            }
            Button {
                if tree.mode == .independent { tree.select(node) }
                else { node.open(in: browser) }
            } label: {
                HStack(spacing: 0) {
                    FolioDensityLabel(title: Text(node.name), fileIcon: Image(directoryAt: node.location))
                    if node.isLoading {
                        ProgressView().controlSize(.mini)
                    }
                }
                .contentShape(Rectangle())
            }
            .help(BreadcrumbPath(location: node.location).text + (badge.map { "\n" + $0.label } ?? ""))
            .accessibilityValue(selected ? "已选中" : "")
            .accessibilityIdentifier((browser.isLive ? "sidebar.tree." : "sidebar.") + node.location.id)
            .contextMenu {
                ContextMenuButton(title: "在当前面板打开", shortcut: openShortcut) { node.open(in: browser) }
                Button("锁定为根") { tree.lockRoot(node) }
            }
            .overlay(alignment: .leading) {
                if let badge {
                    let size = metrics.fileIconSize
                    Image(systemName: badge.symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(badge == .dirty ? Color.accentColor : .secondary)
                        .background(.background, in: Circle())
                        .offset(x: FolioVisualStyle.Spacing.small + size - 7, y: size * 0.33)
                        .allowsHitTesting(false)
                        .accessibilityLabel(badge.label)
                        .accessibilityIdentifier("tree.git.\(node.location.id)")
                }
            }
        }
        .buttonStyle(.plain)
        .modifier(FolioSelectionStyle(
            isSelected: selected, isFocused: false,
            boundaries: .init(contrast: contrast, reduceTransparency: reduceTransparency)
        ))
        .overlay { if selected { SidebarSelectionOutline() } }
        #if os(macOS)
        .background {
            if browser.isLive {
                NavigationDrop(browser: browser, target: .tree(tree, node))
                    .accessibilityHidden(true)
            }
        }
        #endif
        if node.isExpanded, let message = node.errorMessage ?? node.warning {
            Text(message).font(.caption).foregroundStyle(.secondary)
            if node.errorMessage != nil {
                Button("重试") { Task { await node.expand(using: browser.localFiles) } }
                    .buttonStyle(.borderless)
            }
        }
    }
}
