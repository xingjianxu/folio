import SwiftUI
import UniformTypeIdentifiers

struct TabDrag: Codable, Transferable {
    let id: UUID
    let strip: UUID
    let isLocation: Bool

    static let locationType = UTType(exportedAs: "cn.bixlab.Folio.location-tab", conformingTo: .data)

    static var transferRepresentation: some TransferRepresentation {
        // File drags can carry JSON for favorites. Only location tabs can split panes.
        CodableRepresentation(contentType: locationType)
            .visibility(.ownProcess)
            .exportingCondition { $0.isLocation }
        CodableRepresentation(contentType: .json)
            .visibility(.ownProcess)
    }
}

/// Visible tabs and the add buttons (also available with a hidden strip)
/// accept the same payload. Only a completed drop may change either list.
struct TabDrop<Item: WorkspaceTab>: ViewModifier {
    let list: TabList<Item>
    var target: UUID?
    @State private var targeted = false
    @Environment(\.folioTheme) private var theme
    #if os(macOS)
    @Environment(\.tabWindow) private var window
    @Environment(\.openWindow) private var openWindow
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    #endif

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    let shape = RoundedRectangle(cornerRadius: 6)
                    shape.fill(.tint.opacity(list is PaneState ? 0.13 : 0))
                        .overlay { shape.strokeBorder(.tint, lineWidth: 2) }
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: TabDrag.self) { items, _ in
                guard items.count == 1, let dragged = items.first else { return false }
                if let target, list.tabs.contains(where: { $0.id == dragged.id }) {
                    return list.moveTab(dragged.id, onto: target)
                }
                #if os(macOS)
                guard let window, window.policy.drop(
                    dragged.id, from: dragged.strip, in: window.id, into: list, before: target
                ) else { return false }
                if let pane = list as? PaneState { layout?.activate(pane) }
                // The policy checked this exact scene ID is still open.
                openWindow(id: MainWindowScene.id, value: window.id)
                return true
                #else
                return false
                #endif
            } isTargeted: { inside in
                #if os(macOS)
                if let pane = list as? PaneState, let window {
                    targeted = inside && window.policy.acceptsLocationDrag(in: window.id, into: pane, before: target)
                    return
                }
                #endif
                targeted = inside
            }
            .animation(list is PaneState && !theme.reduceMotion ? .easeOut(duration: 0.1) : nil, value: targeted)
    }
}

#if os(macOS)
private struct TabBounds: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, next in next }
    }
}
#endif

struct TabStrip<Item: WorkspaceTab, Icon: View>: View {
    let list: TabList<Item>
    let title: (Item) -> String
    let identifier: String
    var fileStyle: FolioTheme.FileTabStyle? = nil
    @ViewBuilder let icon: (Item) -> Icon

    @State private var groupingID: UUID?
    @State private var groupName = ""
    @State private var stripID = UUID()
    @State private var hoveredTabID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.folioTheme) private var theme
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    #if os(macOS)
    @State private var bounds: [UUID: CGRect] = [:]
    @Environment(\.tabWindow) private var window
    @Environment(\.controlActiveState) private var activation

    private func tabAt(_ x: CGFloat) -> Item? {
        list.tabs.first { item in
            guard let frame = bounds[item.id] else { return false }
            return frame.minX <= x && x < frame.maxX
        }
    }

    private func trackHover(_ x: CGFloat?) {
        let id = x.flatMap(tabAt)?.id
        if hoveredTabID != id { hoveredTabID = id }
    }
    #endif

    private var active: Bool {
        #if os(macOS)
        if activation == .inactive { return false }
        #endif
        guard let pane = list as? PaneState, let layout else { return true }
        return layout.activePane === pane
    }

    private var spacing: CGFloat {
        switch fileStyle {
        case .integrated: 0
        case .floating: 2
        case nil: FolioVisualStyle.Spacing.small
        }
    }

    private func tabWidth(_ width: CGFloat) -> CGFloat {
        let count = CGFloat(list.tabs.count)
        if fileStyle != nil, width < 250, count <= 2 {
            return max(72, (width - 6) / count - spacing)
        }
        // Leave room to double-click after the last tab.
        let slot = (width - 44) / count - spacing
        return fileStyle == nil ? min(420, max(104, slot)) : min(300, max(112, slot))
    }

    var body: some View {
        GeometryReader { geometry in
            strip(tabWidth: tabWidth(geometry.size.width))
        }
        .frame(height: fileStyle == .integrated ? 32 : 28)
        #if os(macOS)
        .coordinateSpace(name: stripID)
        .onPreferenceChange(TabBounds.self) { bounds = $0 }
        .background {
            PointerInput(tabs: true, tabHover: trackHover) { action, x, _, _ in
                let hit = tabAt(x)
                switch action {
                case .middle:
                    guard let hit, !hit.isPinned, list.tabs.count > 1 else { return false }
                    list.closeTab(hit.id)
                case .doubleClick:
                    guard hit == nil, !bounds.isEmpty else { return false }
                    list.addTab()
                case let .switchTab(step): list.stepTab(by: step)
                default: return false
                }
                if let pane = list as? PaneState { layout?.activate(pane) }
                return true
            }
        }
        .onChange(of: activation) {
            if activation == .inactive { hoveredTabID = nil }
        }
        .onChange(of: ObjectIdentifier(list), initial: true) {
            if let window { window.policy.register(stripID, list: list, in: window.id) }
        }
        .onDisappear { window?.policy.unregister(stripID) }
        #endif
        .alert("新建标签组", isPresented: Binding(
            get: { groupingID != nil },
            set: { if !$0 { groupingID = nil } }
        ), presenting: groupingID) { id in
            TextField("组名", text: $groupName)
            Button("取消", role: .cancel) {}
            Button("创建") { list.createGroup(named: groupName, for: id) }
                .disabled(list.availableGroupName(groupName) == nil)
        } message: { _ in
            Text("输入一个未使用的组名。")
        }
    }

    private func strip(tabWidth: CGFloat) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: spacing) {
                    ForEach(list.tabs) { item in
                        tab(item, width: tabWidth, hovered: item.id == hoveredTabID)
                            .frame(width: tabWidth)
                    }
                }
                .padding(.horizontal, 3)
                .frame(height: fileStyle == .integrated ? 32 : 28)
                .animation(fileStyle != nil && !theme.reduceMotion ? .easeInOut(duration: 0.16) : nil,
                           value: list.tabs.map(\.id))
            }
            .scrollIndicators(.hidden)
            .background {
                if fileStyle != .integrated {
                    let track = RoundedRectangle(cornerRadius: 8)
                    if fileStyle == .floating { track.fill(theme.bar.style) }
                    track.fill(.primary.opacity(scheme == .dark ? 0.09 : 0.055))
                }
            }
            .onChange(of: list.selectedTab.id, initial: true) {
                reader.scrollTo(list.selectedTab.id)
            }
            .onChange(of: list.tabs.map(\.id)) {
                reader.scrollTo(list.selectedTab.id)
            }
            .onChange(of: fileStyle) { reader.scrollTo(list.selectedTab.id) }
        }
    }

    func actions(for item: Item, shortcuts: MenuShortcuts? = .current) -> ContextMenuButtons {
        // Location and task tabs share this strip, but keyboard actions target different lists.
        func hint(_ location: WindowAction, _ task: WindowAction, group: TabGroup? = nil) -> MenuShortcut? {
            guard let shortcuts, list.selectedTab === item else { return nil }
            let target = group?.id.uuidString
            if list === shortcuts.context.layout?.activePane {
                return shortcuts.hint(for: .window(location, target))
            }
            if list === shortcuts.context.window?.session.workspace {
                return shortcuts.hint(for: .window(task, target))
            }
            return nil
        }

        return ContextMenuButtons(scope: .tab) { action in
            switch action {
            case .pin:
                return [.init(item.isPinned ? "取消固定" : "固定标签", shortcut: hint(.pinTab, .pinTask)) {
                    list.togglePin(item.id)
                }]
            case .newGroup:
                return [.init(action.title, shortcut: hint(.createGroup, .createTaskGroup)) {
                    groupName = ""
                    groupingID = item.id
                }]
            case .moveToGroup:
                return list.groups.map { group in
                    .init("移到「\(group.name)」", enabled: item.group != group,
                          shortcut: hint(.group, .taskGroup, group: group)) { list.setGroup(group, for: item.id) }
                }
            case .ungroup where item.group != nil:
                return [.init(action.title, shortcut: hint(.leaveGroup, .leaveTaskGroup)) {
                    list.setGroup(nil, for: item.id)
                }]
            case .close:
                return [.init(action.title, enabled: !item.isPinned && list.tabs.count > 1,
                              shortcut: hint(.closeTab, .closeTask)) { list.closeTab(item.id) }]
            default: return []
            }
        }
    }

    private func tab(_ item: Item, width: CGFloat, hovered: Bool) -> some View {
        let shown = (list as? PaneState).map { SpringNavigation.shared.displayedTab(in: $0).id }
        let selected = item.id == (shown ?? list.selectedTab.id)
        let name = title(item)
        let canClose = !item.isPinned && list.tabs.count > 1
        let showClose = fileStyle == nil || selected || hovered
        return HStack(spacing: FolioVisualStyle.Spacing.small) {
            Button {
                if let pane = list as? PaneState { layout?.activate(pane) }
                list.selectTab(item.id)
            } label: {
                HStack(spacing: FolioVisualStyle.Spacing.small) {
                    if let group = item.group {
                        groupBadge(group, width: width)
                    }
                    Label { Text(name) } icon: {
                        if item.isPinned { Image(systemName: "pin.fill") }
                        else if width >= 96 { icon(item) }
                    }
                    .fontWeight(selected ? .semibold : .regular)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: fileStyle == .integrated ? 32 : 24)
                .contentShape(Rectangle())
                .draggable(TabDrag(id: item.id, strip: stripID, isLocation: item is LocationTab))
            }
            .accessibilityLabel(name)
            .help(item.group.map { "\($0.name) · \(name)" } ?? name)
            .accessibilityIdentifier("\(identifier).\(item.id)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue([selected ? "已选中" : nil, item.isPinned ? "已固定" : nil, item.group?.name]
                .compactMap { $0 }.joined(separator: "，"))
            .accessibilityActions {
                if canClose && !showClose {
                    Button("关闭\(name)") { list.closeTab(item.id) }
                }
            }

            if canClose {
                // Reserve the hit area so revealing the button never shifts the title.
                if showClose {
                    Button { list.closeTab(item.id) } label: {
                        Label("关闭\(name)", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .help(selected ? SettingsStore.shared.active.hint("关闭标签", for: .window(item is LocationTab ? .closeTab : .closeTask)) : "关闭标签")
                    .accessibilityIdentifier("\(identifier).close.\(item.id)")
                } else {
                    Color.clear.frame(width: 20, height: 20)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? .primary : .secondary)
        .padding(.leading, width < 96 ? 3 : FolioVisualStyle.Spacing.medium)
        .padding(.trailing, FolioVisualStyle.Spacing.small)
        .frame(height: fileStyle == .integrated ? 32 : 24)
        .background {
            tabBackground(selected: selected, hovered: hovered, last: item.id == list.tabs.last?.id)
        }
        .contentShape(Rectangle())
        .contextMenu { actions(for: item) }
        .modifier(TabDrop(list: list, target: item.id))
        #if os(macOS)
        .overlay {
            if let tab = item as? LocationTab, tab.browser.isLive {
                NavigationDrop(browser: tab.browser, target: .tab(tab))
                    .accessibilityHidden(true)
            }
        }
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: TabBounds.self, value: [item.id: geometry.frame(in: .named(stripID))])
            }
        }
        #else
        .onHover { isInside in
            if isInside {
                hoveredTabID = item.id
            } else if hoveredTabID == item.id {
                hoveredTabID = nil
            }
        }
        #endif
        .id(item.id)
    }

    @ViewBuilder private func groupBadge(_ group: TabGroup, width: CGFloat) -> some View {
        if fileStyle == nil {
            Text(group.name)
                .font(.caption)
                .frame(maxWidth: 76)
                .padding(.horizontal, FolioVisualStyle.Spacing.small)
                .background(.tint.opacity(0.15), in: Capsule())
        } else if width < 110 {
            Circle().fill(.tint).frame(width: 5, height: 5)
        } else {
            ViewThatFits(in: .horizontal) {
                Text(group.name)
                Text(group.name.prefix(1))
            }
            .font(.caption)
            .padding(.horizontal, 4)
            .background(.tint.opacity(0.15), in: Capsule())
            .frame(maxWidth: min(76, width - 90))
            .fixedSize()
        }
    }

    @ViewBuilder private func tabBackground(selected: Bool, hovered: Bool, last: Bool) -> some View {
        let hoverOpacity = contrast == .increased ? 0.18 : 0.10
        let shape = RoundedRectangle(cornerRadius: 6)
        let integrated = fileStyle == .integrated
        let emphasized = contrast == .increased || (fileStyle != nil && theme.marksSelection)
        ZStack {
            if integrated {
                if selected {
                    // Continue the selected surface through the header's bottom separator.
                    let surface = UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                    surface.fill(.background)
                        .overlay { surface.strokeBorder(.primary.opacity(emphasized ? 0.9 : 0.12)) }
                        .padding(.bottom, -2)
                        .clipped()
                } else if !last {
                    HStack {
                        Spacer()
                        Divider().frame(height: 14).offset(x: 1)
                    }
                }
            } else if selected {
                shape.fill(.background)
                    .overlay { shape.fill(.primary.opacity(scheme == .dark ? 0.20 : 0)) }
                    .overlay { shape.strokeBorder(.primary.opacity(emphasized ? 0.9 : 0.07)) }
                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
            }
            shape.fill(.primary.opacity(selected ? hoverOpacity * 0.6 : hoverOpacity))
                .padding(integrated ? 3 : 0)
                .opacity(hovered && !(integrated && selected) ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
        }
        .opacity(fileStyle == nil || active || emphasized ? 1 : 0.68)
        .animation(fileStyle != nil && !theme.reduceMotion ? .easeOut(duration: 0.12) : nil, value: selected)
    }
}

struct TaskTabMenu: View {
    let workspace: WorkspaceState
    @Binding var expanded: Bool
    let compact: Bool

    var body: some View {
        let current = workspace.selectedTab
        Menu {
            ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { index, tab in
                let name = tab.browser.tabTitle ?? "新任务"
                let group = tab.group.map { "\($0.name) · " } ?? ""
                let title = "\(index + 1)　\(group)\(name)" + (tab.isPinned ? "（固定）" : "")
                Button {
                    workspace.selectTab(tab.id)
                } label: {
                    if tab === current {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
                .accessibilityIdentifier("taskChoice.\(tab.id)")
            }
            Divider()
            if compact && !expanded {
                Button("新建任务标签", systemImage: "plus.square.on.square") { workspace.addTab() }
                    .accessibilityIdentifier("newTaskTab")
            }
            Button(expanded ? "收起任务标签栏" : "展开任务标签栏",
                   systemImage: expanded ? "chevron.up" : "chevron.down") {
                expanded.toggle()
            }
            Button("关闭当前任务标签", systemImage: "xmark") {
                workspace.closeTab(current.id)
            }
            .disabled(current.isPinned)
        } label: {
            if compact {
                Image(systemName: "square.stack")
            } else {
                Label("\(workspace.tabs.count)", systemImage: "square.stack")
                    .labelStyle(.titleAndIcon)
            }
        }
        .menuIndicator(compact ? .hidden : .automatic)
        .accessibilityLabel("切换任务标签")
        .accessibilityValue(current.browser.tabTitle ?? "新任务")
        .accessibilityIdentifier("taskSwitcher")
        .help("切换任务标签 · " + (current.browser.tabTitle ?? "新任务"))
    }
}

struct TaskTabStrip: View {
    let workspace: WorkspaceState

    var body: some View {
        HStack(spacing: FolioVisualStyle.Spacing.medium) {
            TabStrip(
                list: workspace,
                title: { $0.browser.tabTitle ?? "新任务" },
                identifier: "taskTab",
                icon: { _ in Image(systemName: "square.stack") }
            )
            .font(.callout)
            NewTaskButton(workspace: workspace)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, FolioVisualStyle.Spacing.medium)
        .frame(height: 30)
    }
}

struct NewTaskButton: View {
    let workspace: WorkspaceState

    var body: some View {
        Button("新建任务标签", systemImage: "plus.square.on.square") { workspace.addTab() }
            .labelStyle(.iconOnly)
            .help(SettingsStore.shared.active.hint("新建任务标签", for: .window(.newTask)))
            .accessibilityIdentifier("newTaskTab")
            .modifier(TabDrop(list: workspace))
    }
}
