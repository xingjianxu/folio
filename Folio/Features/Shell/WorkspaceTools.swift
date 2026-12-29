import SwiftUI

/// Keep the pane subtree in one place as the current selection changes.
struct WorkspaceTools: ViewModifier {
    let layout: ToolbarLayout?
    let scope: ToolbarStore.Scope
    let context: CommandContext
    @Binding var isInspectorPresented: Bool

    func body(content: Content) -> some View {
        let extra = layout?.extra
        let controls = extra?.visibleControls(in: context) ?? []
        let position = controls.isEmpty ? nil : extra?.placement
        let bar = extra.map {
            ExtraToolbarView(configuration: $0, controls: controls,
                             buttons: ToolbarButtons(context: context, isInspectorPresented: $isInspectorPresented,
                                                     prefix: "extra-"))
        }
        HStack(spacing: 0) {
            if layout?.showsActivity == true {
                activity
                Divider()
            }
            if position == .left {
                bar
                Divider()
            }
            VStack(spacing: 0) {
                if position == .top {
                    bar
                    Divider()
                }
                content
                    .overlay {
                        if position == .floating {
                            FloatingToolbar { bar }.id(scope)
                        }
                    }
                if position == .bottom {
                    Divider()
                    bar
                }
            }
            if position == .right {
                Divider()
                bar
            }
        }
    }

    private var activity: some View {
        let buttons = ToolbarButtons(context: context, isInspectorPresented: $isInspectorPresented, prefix: "activity-")
        let actions: [ToolbarAction] = [.fullSearch, .shelfPanel, .history, .inspector]
        return VStack(spacing: 8) {
            ForEach(actions, id: \.self) { action in
                let label = action.label(in: context.layout, inspector: isInspectorPresented)
                buttons.button(action, title: label.title, symbol: label.symbol, mode: .icons,
                               enabled: action.isAvailable(in: context))
                    .frame(width: 32, height: 28)
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.borderless)
        .font(.title3)
        .padding(.vertical, 6)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("活动栏")
    }
}

private struct ExtraToolbarView: View {
    let configuration: ExtraToolbar
    let controls: [ToolbarEntry.Control]
    let buttons: ToolbarButtons

    var body: some View {
        let vertical = configuration.placement.vertical
        let mode = configuration.mode.resolved(SettingsStore.shared.active)
        ViewThatFits {
            rows(vertical: vertical, mode: mode)
            if vertical && mode != .icons { rows(vertical: true, mode: .icons) }
            Menu("附加工具栏", systemImage: "ellipsis.circle") {
                ForEach(controls) { control in
                    if control.entry.kind == .divider {
                        Divider()
                    } else if !control.actions.isEmpty {
                        buttons.item(control, mode: .both)
                    }
                }
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("extra-overflow")
            .help("附加工具栏")
            .fixedSize()
        }
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .lineLimit(1)
        .padding(6)
        .frame(maxWidth: vertical ? 128 : (configuration.placement == .floating ? nil : .infinity),
               maxHeight: vertical ? .infinity : nil, alignment: .topLeading)
        .background(.bar)
    }

    private func rows(vertical: Bool, mode: ToolbarLayout.Mode) -> some View {
        let horizontal = AnyLayout(HStackLayout(spacing: 10))
        let column = AnyLayout(VStackLayout(spacing: 6))
        let stack = vertical ? horizontal : column
        let line = vertical ? column : horizontal
        let length = (controls.count + configuration.rows - 1) / configuration.rows
        return stack {
            ForEach(Array(stride(from: 0, to: controls.count, by: max(1, length))), id: \.self) { start in
                line {
                    ForEach(controls[start..<min(start + length, controls.count)]) { control in
                        switch control.entry.kind {
                        case .space: Spacer(minLength: 12)
                        case .divider:
                            if vertical { VStack { Divider() }.frame(width: 20) }
                            else { HStack { Divider() }.frame(height: 20) }
                        case .button, .menu:
                            buttons.item(control, mode: mode)
                                .fixedSize()
                                .frame(minWidth: 22, minHeight: 22)
                        }
                    }
                }
            }
        }
    }
}

private struct FloatingToolbar<Bar: View>: View {
    @ViewBuilder let bar: () -> Bar
    @State private var size: CGSize = .zero
    @State private var origin: CGPoint?
    @GestureState private var translation: CGSize = .zero

    var body: some View {
        GeometryReader { area in
            let bounds = area.size
            let initial = origin ?? CGPoint(x: 0, y: bounds.height)
            let limit = CGPoint(x: max(0, bounds.width - size.width), y: max(0, bounds.height - size.height))
            let x = min(limit.x, max(0, initial.x))
            let y = min(limit.y, max(0, initial.y))
            HStack(spacing: 0) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(coordinateSpace: .global)
                        .updating($translation) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            origin = CGPoint(x: min(limit.x, max(0, x + value.translation.width)),
                                             y: min(limit.y, max(0, y + value.translation.height)))
                        })
                    .accessibilityLabel("移动附加工具栏")
                    .accessibilityIdentifier("extra-handle")
                    .help("拖动附加工具栏")
                bar()
            }
            .background(.bar, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: min(limit.x, max(0, x + translation.width)),
                    y: min(limit.y, max(0, y + translation.height)))
        }
        .padding(8)
    }
}
