import SwiftUI

struct MainToolbar: ToolbarContent {
    let layout: PaneLayout
    let context: CommandContext
    @Binding var pathEdit: PathEdit?
    let tags: TagSession?
    @Binding var isInspectorPresented: Bool
    @Binding var savingLayout: Bool
    @Binding var removingLayout: LayoutPreset?
    let compact: Bool
    let availableWidth: CGFloat
    let controls: [ToolbarEntry.Control]?
    let mode: ToolbarLayout.Mode
    let edit: () -> Void
    let favorites: FavoritePresentation

    private var browser: BrowserState { context.browser }
    private var buttons: ToolbarButtons {
        ToolbarButtons(context: context, isInspectorPresented: $isInspectorPresented)
    }

    // Reserve a capped title plus the symbol and menu arrow, or just the latter two.
    private var compactSwitcher: Bool { availableWidth < 490 }

    private var remainingWidth: CGFloat {
        guard context.spaces != nil else { return availableWidth }
        return availableWidth - (compactSwitcher ? 54 : 132)
    }

    private var showsLabels: Bool {
        remainingWidth >= 740 && SettingsStore.shared.active[.toolbarLabels] == .flag(true)
    }

    // Leave room for navigation, the trailing icon group and native toolbar insets.
    private var addressWidth: CGFloat {
        if let controls {
            // Custom items can also include text, spacers and user-defined groups.
            let itemWidth: CGFloat = mode == .icons ? 42 : 108
            return max(86, remainingWidth - 96 - CGFloat(controls.count) * itemWidth)
        }
        let reserve: CGFloat = showsLabels ? 662 : (compact ? 246 : 256)
        return max(86, remainingWidth - reserve)
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            let pane = layout.activePane
            let path = SpringNavigation.shared.path(in: pane)
            BreadcrumbBar(browser: path, edit: $pathEdit)
                .id(ObjectIdentifier(path))
                .environment(pane)
                .environment(layout)
                .environment(context.spaces)
                .environment(tags)
                .frame(width: addressWidth)
                // Refresh the native item's cached size on resize, keeping the
                // same field editor (and insertion point) during a live edit.
                .id(pathEdit == nil ? addressWidth : 0)
        }
        if let controls {
            ToolbarItem(placement: .navigation) { viewMenu }
            ForEach(controls) { control in
                let entry = control.entry
                if entry.kind == .space {
                    if #available(macOS 26.0, iOS 26.0, *) {
                        ToolbarSpacer(.flexible, placement: .primaryAction)
                    } else {
                        ToolbarItem(placement: .primaryAction) { Spacer(minLength: 16) }
                    }
                } else if entry.kind == .divider {
                    ToolbarItem(placement: .primaryAction) {
                        HStack { Divider() }.frame(height: 18)
                    }
                } else if !control.actions.isEmpty {
                    ToolbarItem(placement: .primaryAction) { buttons.item(control, mode: mode) }
                }
            }
        } else {
            if tight {
                // With both switchers in a narrow window, native inter-item padding
                // would push the workspace button into the toolbar overflow menu.
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 0) {
                        ForEach(ToolbarLayout.navigationActions, id: \.self) { action in
                            standard(action, iconWidth: iconWidth)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 16))
                }
            } else {
                ToolbarItemGroup(placement: .navigation) {
                    ForEach(ToolbarLayout.navigationActions, id: \.self) { action in
                        standard(action, iconWidth: nil)
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 0) {
                    viewMenu.menuStyle(.borderlessButton).frame(width: iconWidth)
                    Divider().frame(height: 18).padding(.horizontal, 3)
                    standard(.split, iconWidth: iconWidth)
                        .foregroundStyle(layout.isSplit ? Color.accentColor : .primary)
                        .help(SettingsStore.shared.active.hint(layout.isSplit ? "保留当前栏" : "左右分栏", for: .toggleSplit))
                    standard(.inspector, iconWidth: iconWidth)
                        .foregroundStyle(isInspectorPresented ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .regular))
                .tint(.primary)
            }
        }
        if let spaces = context.spaces {
            let switcher = ToolbarItem(placement: .primaryAction) {
                ToolbarSpaceSwitcher(spaces: spaces, compact: compactSwitcher)
            }
            if #available(macOS 26.1, iOS 27.0, *) {
                switcher.visibilityPriority(.high)
            } else {
                switcher
            }
        }
    }

    private var tight: Bool { remainingWidth < 330 }
    private var iconWidth: CGFloat { tight ? 25 : (compact ? 32 : 36) }

    private var viewMenu: some View {
        Menu("视图", systemImage: "list.bullet") {
            Button("反转名称排序") { BrowserCommand.reverseSort.perform(in: context) }
                .disabled(!BrowserCommand.reverseSort.isAvailable(in: context))
            if browser.isLive {
                if browser.flatOptions != nil {
                    Button("关闭平铺", action: browser.closeFlat)
                } else {
                    Button("平铺浏览") {
                        browser.showFlat(FlatOptions(excludeHidden: !browser.showsHiddenItems))
                    }
                    .disabled(!browser.canShowFlat)
                }
                if browser.rowZoom != 0 {
                    Button("重置列表缩放") { browser.rowZoom = 0 }
                }
            }
            if browser.isLive, FavoriteStore.shared != nil {
                Button("快速收藏", systemImage: "star") { favorites.showsQuick.toggle() }
            }
            Button("快速查看", systemImage: "eye", action: browser.requestQuickLook)
                .disabled(!browser.canQuickLook)
            Toggle("显示检查器", isOn: $isInspectorPresented)
            Divider()
            LayoutPresetMenu(layout: layout, saving: $savingLayout, removing: $removingLayout)
            Button("编辑工具栏…", action: edit)
        }
        .menuIndicator(.hidden)
        .accessibilityIdentifier("viewOptions")
    }

    private func standard(_ action: ToolbarAction, iconWidth: CGFloat?) -> some View {
        let mode: ToolbarLayout.Mode = showsLabels ? .both : .icons
        let label = action.label(in: layout, inspector: isInspectorPresented)
        return buttons.button(action, title: label.title, symbol: label.symbol,
                              mode: mode, enabled: action.isAvailable(in: context), iconWidth: iconWidth)
    }
}

@MainActor
struct ToolbarButtons {
    let context: CommandContext
    @Binding var isInspectorPresented: Bool
    var prefix = ""

    @ViewBuilder
    func item(_ control: ToolbarEntry.Control, mode: ToolbarLayout.Mode) -> some View {
        let layout = context.layout
        let entry = control.entry
        let label = entry.label(in: layout, inspector: isInspectorPresented)
        if entry.kind == .menu {
            Menu {
                ForEach(control.actions, id: \.self) { action in
                    let child = action.label(in: layout, inspector: isInspectorPresented)
                    button(action, title: child.title, symbol: child.symbol, mode: .both,
                           enabled: control.id.enabled.contains(action))
                }
            } label: {
                caption(label.title, symbol: label.symbol, mode: mode)
            }
            .disabled(control.id.enabled.isEmpty)
            .accessibilityIdentifier(prefix + "toolbar-group")
            .help(label.title)
        } else if let action = control.actions.first {
            button(action, title: label.title, symbol: label.symbol, mode: mode,
                   enabled: control.id.enabled.contains(action))
        }
    }

    func button(_ action: ToolbarAction, title: String, symbol: String, mode: ToolbarLayout.Mode,
                enabled: Bool, iconWidth: CGFloat? = nil) -> some View {
        Button {
            if let command = action.command {
                command.perform(in: context)
            } else {
                isInspectorPresented.toggle()
            }
        } label: {
            caption(title, symbol: symbol, mode: mode)
                .frame(width: mode == .icons ? iconWidth : nil, height: iconWidth == nil ? nil : 32)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityIdentifier(prefix + action.identifier)
        .help(SettingsStore.shared.active.hint(title, for: action.command ?? .window(.inspector)))
    }

    @ViewBuilder
    private func caption(_ title: String, symbol: String, mode: ToolbarLayout.Mode) -> some View {
        let label = Label(title, systemImage: symbol)
        switch mode {
        case .both: label.labelStyle(.titleAndIcon)
        case .labels: label.labelStyle(.titleOnly)
        default: label.labelStyle(.iconOnly)
        }
    }
}

/// Keep focus observation outside the scene root. Rebuilding the toolbar for
/// every focus preference update can otherwise loop while a sheet opens.
struct ToolbarFocus: View {
    @FocusedValue(\.browserCommandFocus) private var current
    @Binding var focus: BrowserCommandFocus

    var body: some View {
        Color.clear.onChange(of: current, initial: true) { focus = current ?? .browser }
    }
}
