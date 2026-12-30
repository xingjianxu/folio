import SwiftUI

struct BrowserPaneContent: View {
    let pane: PaneState
    let layout: PaneLayout
    @State private var compactActions = false
    @FocusState private var browserFocused: Bool
    @Environment(\.paneNavigation) private var navigation
    @Environment(\.folioTheme) private var theme
    @Environment(SpaceSwitcher.self) private var spaces: SpaceSwitcher?
    #if os(macOS)
    @State private var surface = PaneDropSurface()
    #endif

    var body: some View {
        let browser = SpringNavigation.shared.browser(in: pane)
        let event = pane.linkEvent
        let integrated = theme.fileTabStyle == .integrated
        let visibility = VisibilitySettings(profile: SettingsStore.shared.active, space: spaces?.session.space.id)

        VStack(spacing: 0) {
            HStack(spacing: compactActions ? 0 : 4) {
                if layout.panes.count > 1 {
                    PaneRoleView(layout: layout, pane: pane)
                        .font(.callout.weight(.medium))
                        .padding(.trailing, compactActions ? 4 : 0)
                }
                if let group = pane.link.group {
                    LinkGroupBadge(group: group, paused: pane.link.paused)
                }
                TabStrip(
                    list: pane,
                    title: { $0.browser.tabTitle ?? "无法读取目录" },
                    identifier: "locationTab",
                    fileStyle: theme.fileTabStyle,
                    icon: { Image(directoryAt: $0.browser.currentLocation).fileIconSize() }
                )
                .font(.callout)
                paneControls(browser)
                if layout.isMaximized {
                    Button("还原面板布局", systemImage: "arrow.down.right.and.arrow.up.left", action: layout.toggleMaximized)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("还原面板布局")
                        .frame(width: 28, height: 28)
                        .accessibilityIdentifier("restorePaneLayout")
                }
                newTabButton
            }
            .padding(.leading, compactActions ? 4 : 10)
            .padding(.top, 4)
            .padding(.bottom, integrated ? 0 : 4)
            .background(alignment: .bottom) {
                if integrated {
                    Rectangle().fill(theme.bar.style)
                        .overlay(.primary.opacity(0.045))
                        .overlay(alignment: .bottom) { Divider() }
                }
            }
            if !integrated { Divider() }
            if let navigation {
                PaneNavigationBar(pane: pane, layout: layout, navigation: navigation, compact: compactActions)
                    .zIndex(1)
            }
            if pane.selectedTab.peek != nil {
                PeekBar(pane: pane, layout: layout)
                Divider()
            }
            BrowserView(browser: browser)
                .focused($browserFocused)
                .onKeyPress(.escape) {
                    guard layout.activePane === pane, pane.selectedTab.peek === browser,
                          browser.filterQuery.isEmpty, browser.archive == nil else { return .ignored }
                    pane.selectedTab.closePeek()
                    return .handled
                }
                .onChange(of: visibility, initial: true) { browser.applyVisibility(visibility) }
                .onChange(of: ObjectIdentifier(browser)) { browser.applyVisibility(visibility) }
                #if os(macOS)
                .overlay { NavigationDrop(browser: browser) }
                .overlay { TabDockDrop(layout: layout, leaf: pane.id) }
                .environment(surface)
                .overlay(alignment: .bottomLeading) {
                    if let label = SpringNavigation.shared.description(in: pane) {
                        Text(label)
                            .font(.callout.weight(.medium))
                        .padding(.trailing, compactActions ? 4 : 0)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            .padding(6)
                            .allowsHitTesting(false)
                    }
                }
                #endif
        }
        .environment(pane)
        .onGeometryChange(for: Bool.self) { $0.size.width < 320 } action: { compactActions = $0 }
        .task(id: event) {
            if let event { await layout.propagate(event) }
        }
    }

    @ViewBuilder private func paneControls(_ browser: BrowserState) -> some View {
        if !compactActions, pane.selectedTab.peek == nil {
            peekButton(browser)
                .frame(width: 28, height: 28)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .tint(.secondary)
        }
        BrowserViewMenu(browser: browser)
            .tint(.secondary)
        if compactActions {
            Menu {
                if pane.selectedTab.peek == nil { peekButton(browser) }
                Menu("选择模式") { SelectionModePicker(pane: pane) }
            } label: {
                Label("更多面板操作", systemImage: pane.selectionMode == .standard ? "ellipsis.circle" : "checkmark.square.fill")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 26, height: 28)
            .tint(pane.selectionMode == .standard ? Color.secondary : Color.accentColor)
            .help("临时展开与选择模式 · " + pane.selectionMode.title)
            .accessibilityIdentifier("paneActions")
        } else {
            selectionButton
        }
    }

    private func peekButton(_ browser: BrowserState) -> some View {
        Button("临时展开", systemImage: "rectangle.expand.vertical") {
            layout.activate(pane)
            pane.selectedTab.beginPeek()
        }
        .help("临时展开文件或文件夹")
        .disabled(Peek(browser) == nil || browser !== pane.browser)
        .accessibilityIdentifier("beginPeek")
    }

    private var selectionButton: some View {
        let mode = pane.selectionMode
        let next: BrowserSelectionMode = mode == .standard ? .checkbox : .standard
        let icon = switch mode {
        case .standard: "checkmark.square"
        case .checkbox: "checkmark.square.fill"
        case .professional: "checklist"
        }
        return Button("切换到" + next.title, systemImage: icon) {
            pane.selectionMode = next
            pane.browser.listFocusRequest = UUID()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .frame(width: 28, height: 28)
        .tint(mode == .standard ? Color.secondary : Color.accentColor)
        .help(mode.title + " · 点击切换到" + next.title + "，右键选择模式")
        .accessibilityIdentifier("checkboxSelection")
        .contextMenu {
            // Choosing a mode also returns focus to the browser. A keyboard command leaves focus alone.
            SelectionModePicker(pane: pane, shortcuts: browserFocused ? .current : nil)
        }
    }

    private var newTabButton: some View {
        Button("新建标签页", systemImage: "plus") {
            layout.activate(pane)
            pane.addTab()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .tint(.primary)
        .help(SettingsStore.shared.active.hint("新建标签页", for: .window(.newTab)))
        .frame(width: compactActions ? 22 : 28, height: 28)
        .padding(.trailing, compactActions ? 2 : FolioVisualStyle.Spacing.small)
        .accessibilityIdentifier("newLocationTab")
        .modifier(TabDrop(list: pane))
    }
}
