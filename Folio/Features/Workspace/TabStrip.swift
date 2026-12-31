import SwiftUI
import UniformTypeIdentifiers

struct TabDrag: Codable, Transferable {
    let id: UUID
    let strip: UUID

    static let locationType = UTType(exportedAs: "cn.bixlab.Folio.location-tab", conformingTo: .data)

    static var transferRepresentation: some TransferRepresentation {
        // The pane-edge receiver checks our private type. SwiftUI tab strips
        // also need the JSON representation to accept an in-process drop.
        CodableRepresentation(contentType: locationType)
            .visibility(.ownProcess)
        CodableRepresentation(contentType: .json)
            .visibility(.ownProcess)
    }
}

struct TabDrop: ViewModifier {
    let list: PaneState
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
                    shape.fill(.tint.opacity(0.13))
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
                layout?.activate(list)
                // The policy checked this exact scene ID is still open.
                openWindow(id: MainWindowScene.id, value: window.id)
                return true
                #else
                return false
                #endif
            } isTargeted: { inside in
                #if os(macOS)
                if let window {
                    targeted = inside && window.policy.acceptsLocationDrag(in: window.id, into: list, before: target)
                    return
                }
                #endif
                targeted = inside
            }
            .animation(!theme.reduceMotion ? .easeOut(duration: 0.1) : nil, value: targeted)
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

struct TabStrip<Icon: View>: View {
    let list: PaneState
    let title: (LocationTab) -> String
    let identifier: String
    var fileStyle: FolioTheme.FileTabStyle = .integrated
    @ViewBuilder let icon: (LocationTab) -> Icon

    @Environment(\.favoriteDestination) private var favoriteDestination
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

    private func tabAt(_ x: CGFloat) -> LocationTab? {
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
        return layout == nil || layout?.activePane === list
    }

    private let stripHeight: CGFloat = 28
    private var tabHeight: CGFloat { fileStyle == .integrated ? stripHeight : 24 }

    private var spacing: CGFloat {
        switch fileStyle {
        case .integrated: 0
        case .floating: 2
        }
    }

    private func tabWidth(_ width: CGFloat) -> CGFloat {
        let count = CGFloat(list.tabs.count)
        if width < 250, count <= 2 {
            return max(72, (width - 6) / count - spacing)
        }
        // Leave room to double-click after the last tab.
        let slot = (width - 44) / count - spacing
        return min(300, max(112, slot))
    }

    var body: some View {
        GeometryReader { geometry in
            strip(tabWidth: tabWidth(geometry.size.width))
        }
        .frame(height: stripHeight)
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
                layout?.activate(list)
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
        .alert("新建标签页组", isPresented: Binding(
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
                .frame(height: stripHeight)
                .animation(!theme.reduceMotion ? .easeInOut(duration: 0.16) : nil,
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

    func actions(for item: LocationTab, destination: FavoriteDestination? = nil, shortcuts: MenuShortcuts? = .current) -> ContextMenuButtons {
        func hint(_ action: WindowAction, group: TabGroup? = nil) -> MenuShortcut? {
            guard let shortcuts, list.selectedTab === item, list === shortcuts.context.layout?.activePane else { return nil }
            return shortcuts.hint(for: .window(action, group?.id.uuidString))
        }

        return ContextMenuButtons(scope: .tab) { action in
            switch action {
            case .pin:
                return [.init(item.isPinned ? "取消固定" : "固定标签页", shortcut: hint(.pinTab)) {
                    list.togglePin(item.id)
                }]
            case .favorite:
                guard let destination, let folder = FavoriteResource.directory(in: item.browser) else { return [] }
                return [.init(action.title, shortcut: hint(.favoriteDirectory)) {
                    guard list.tabs.contains(where: { $0 === item }),
                          FavoriteResource.directory(in: item.browser) == folder else { return }
                    destination.add([folder])
                }]
            case .newGroup:
                return [.init(action.title, shortcut: hint(.createGroup)) {
                    groupName = ""
                    groupingID = item.id
                }]
            case .moveToGroup:
                return list.groups.map { group in
                    .init("移到「\(group.name)」", enabled: item.group != group,
                          shortcut: hint(.group, group: group)) { list.setGroup(group, for: item.id) }
                }
            case .ungroup where item.group != nil:
                return [.init(action.title, shortcut: hint(.leaveGroup)) {
                    list.setGroup(nil, for: item.id)
                }]
            case .close:
                return [.init(action.title, enabled: !item.isPinned && list.tabs.count > 1,
                              shortcut: hint(.closeTab)) { list.closeTab(item.id) }]
            default: return []
            }
        }
    }

    private func tab(_ item: LocationTab, width: CGFloat, hovered: Bool) -> some View {
        let selected = item === SpringNavigation.shared.displayedTab(in: list)
        let name = title(item)
        let canClose = !item.isPinned && list.tabs.count > 1
        let showClose = selected || hovered
        return HStack(spacing: FolioVisualStyle.Spacing.small) {
            Button {
                layout?.activate(list)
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
                .frame(maxWidth: .infinity, minHeight: tabHeight)
                .contentShape(Rectangle())
                .draggable(TabDrag(id: item.id, strip: stripID))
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
                    .help(selected ? SettingsStore.shared.active.hint("关闭标签页", for: .window(.closeTab)) : "关闭标签页")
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
        .frame(height: tabHeight)
        .background {
            tabBackground(selected: selected, hovered: hovered, last: item.id == list.tabs.last?.id)
        }
        .contentShape(Rectangle())
        .contextMenu { actions(for: item, destination: favoriteDestination) }
        .modifier(TabDrop(list: list, target: item.id))
        #if os(macOS)
        .overlay {
            if item.browser.isLive {
                NavigationDrop(browser: item.browser, target: .tab(item))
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
        if width < 110 {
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
        let emphasized = contrast == .increased || theme.marksSelection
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
        .opacity(active || emphasized ? 1 : 0.68)
        .animation(!theme.reduceMotion ? .easeOut(duration: 0.12) : nil, value: selected)
    }
}
