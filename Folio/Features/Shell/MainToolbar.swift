import SwiftUI

struct MainToolbar: View {
    let layout: PaneLayout
    let context: CommandContext
    @Binding var isInspectorPresented: Bool
    @Binding var savingLayout: Bool
    @Binding var removingLayout: LayoutPreset?
    let compact: Bool
    let toolbar: ToolbarLayout?
    let edit: () -> Void

    private var browser: BrowserState { context.browser }
    private var buttons: ToolbarButtons {
        ToolbarButtons(context: context, isInspectorPresented: $isInspectorPresented)
    }

    var body: some View {
        let controls: [ToolbarEntry.Control]? = toolbar?.usesStandardMain == true ? nil :
            toolbar?.titleBarEntries.map { $0.control(in: context) }
        let mode = toolbar?.displayMode(profile: SettingsStore.shared.active) ?? .automatic
        HStack(spacing: 6) {
            viewMenu.frame(width: 28)
            if let controls {
                ViewThatFits(in: .horizontal) {
                    customButtons(controls, mode: mode)
                    if mode != .icons { customButtons(controls, mode: .icons) }
                    Menu("更多工具", systemImage: "ellipsis.circle") {
                        ForEach(controls) { control in
                            if control.entry.kind == .divider {
                                Divider()
                            } else if !control.actions.isEmpty {
                                buttons.item(control, mode: .both)
                            }
                        }
                    }
                    .menuIndicator(.hidden)
                    .frame(width: 28)
                }
            } else {
                standard(.split)
                    .foregroundStyle(layout.isSplit ? Color.accentColor : .primary)
                    .help(SettingsStore.shared.active.hint(layout.isSplit ? "保留当前栏" : "左右分栏", for: .toggleSplit))
                standard(.inspector)
                    .foregroundStyle(isInspectorPresented ? Color.accentColor : .primary)
            }
            if let spaces = context.spaces {
                ToolbarSpaceSwitcher(spaces: spaces, compact: compact)
                    .fixedSize()
            }
        }
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .labelStyle(.iconOnly)
        .font(.system(size: 15))
        .tint(.primary)
    }

    private func customButtons(_ controls: [ToolbarEntry.Control], mode: ToolbarLayout.Mode) -> some View {
        HStack(spacing: 8) {
            ForEach(controls) { control in
                if control.entry.kind == .space {
                    Spacer(minLength: 16)
                } else if control.entry.kind == .divider {
                    Divider().frame(height: 16)
                } else if !control.actions.isEmpty {
                    buttons.item(control, mode: mode)
                }
            }
        }
        .lineLimit(1)
    }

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

    private func standard(_ action: ToolbarAction) -> some View {
        let mode: ToolbarLayout.Mode = !compact && SettingsStore.shared.active[.toolbarLabels] == .flag(true) ? .both : .icons
        let label = action.label(in: layout, inspector: isInspectorPresented)
        return buttons.button(action, title: label.title, symbol: label.symbol,
                              mode: mode, enabled: action.isAvailable(in: context), iconWidth: 28)
    }
}

@MainActor
struct ToolbarButtons {
    let context: CommandContext
    @Binding var isInspectorPresented: Bool
    var prefix = ""
    var activate: (() -> Void)?

    @ViewBuilder
    func item(_ control: ToolbarEntry.Control, mode: ToolbarLayout.Mode, iconWidth: CGFloat? = nil) -> some View {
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
                   enabled: control.id.enabled.contains(action), iconWidth: iconWidth)
        }
    }

    func button(_ action: ToolbarAction, title: String, symbol: String, mode: ToolbarLayout.Mode,
                enabled: Bool, iconWidth: CGFloat? = nil) -> some View {
        Button {
            activate?()
            if let command = action.command {
                command.perform(in: context)
            } else {
                isInspectorPresented.toggle()
            }
        } label: {
            caption(title, symbol: symbol, mode: mode)
                .frame(width: mode == .icons ? iconWidth : nil, height: iconWidth == nil ? nil : 28)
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
