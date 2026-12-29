import SwiftUI

extension EnvironmentValues {
    @Entry var showsMultipleBrowserPanes = false
}

struct PaneLayoutView: View {
    let layout: PaneLayout

    var body: some View {
        let root = layout.dockedRoot
        if case .split = root, !layout.isMaximized {
            GeometryReader { geometry in
                let minimum = root.minimumSize
                let tree = PaneNodeView(layout: layout, node: root)
                    .environment(\.showsMultipleBrowserPanes, layout.panes.count > 1)
                if minimum.width > geometry.size.width || minimum.height > geometry.size.height {
                    ScrollViewReader { reader in
                        ScrollView([.horizontal, .vertical]) {
                            tree.frame(width: max(minimum.width, geometry.size.width),
                                       height: max(minimum.height, geometry.size.height))
                        }
                        .onChange(of: layout.activePane.id, initial: true) {
                            reader.scrollTo(layout.activePane.id)
                        }
                    }
                } else {
                    tree
                }
            }
        } else {
            BrowserPaneContent(pane: layout.activePane, layout: layout)
        }
    }
}

private struct PaneNodeView: View {
    let layout: PaneLayout
    let node: PaneTree<PaneLeaf>
    @Environment(\.folioTheme) private var theme

    var body: some View {
        switch node {
        case let .leaf(.tool(tool)):
            ToolPaneView(tool: tool, layout: layout)
                .id(tool.id)
        case let .leaf(.browser(pane)):
            BrowserPaneContent(pane: pane, layout: layout)
                .id(pane.id)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { layout.activate(pane) })
                .simultaneousGesture(DragGesture().onChanged { _ in layout.activate(pane) })
                .overlay(alignment: .top) {
                    if layout.activePane === pane { marker(for: pane) }
                }
        case let .split(divider, first, second):
            GeometryReader { geometry in
                let horizontal = divider.axis == .horizontal
                let available = max(0, divider.axis.length(of: geometry.size) - 1)
                let length = divider.length(available: available, first: first.minimumSize, second: second.minimumSize)
                let stack = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                stack {
                    PaneNodeView(layout: layout, node: first)
                        .frame(width: horizontal ? length : nil, height: horizontal ? nil : length)
                    Rectangle().fill(.separator)
                        .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
                    PaneNodeView(layout: layout, node: second)
                        .frame(width: horizontal ? available - length : nil, height: horizontal ? nil : available - length)
                }
                .overlay(alignment: .topLeading) {
                    handle(divider, length: length, available: available)
                        .offset(x: horizontal ? length - 4 : 0, y: horizontal ? 0 : length - 4)
                }
                .coordinateSpace(name: divider.id)
            }
        }
    }

    private func marker(for pane: PaneState) -> some View {
        VStack(spacing: 0) {
            Color.accentColor.frame(height: 2)
            if theme.marksSelection {
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前浏览面板：\(layout.position(of: pane))")
        .accessibilityIdentifier("activePaneMarker")
    }

    private func handle(_ divider: PaneDivider, length: CGFloat, available: CGFloat) -> some View {
        let horizontal = divider.axis == .horizontal
        let lock = divider.sizeLock
        let first = horizontal ? "左侧宽度" : "上方高度"
        let second = horizontal ? "右侧宽度" : "下方高度"
        let locked = lock?.side == .first ? first : second
        let share = available > 0 ? length / available : 0
        return Color.clear
            .frame(width: horizontal ? 9 : nil, height: horizontal ? nil : 9)
            .overlay {
                if lock != nil {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .padding(3)
                        .background(.regularMaterial, in: Circle())
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .named(divider.id)).onChanged { drag in
                guard lock == nil, available > 0 else { return }
                let position = horizontal ? drag.location.x : drag.location.y
                layout.resize(divider.id, to: position / available, available: available)
            })
            .onTapGesture(count: 2) { layout.equalize(divider.id) }
            .contextMenu {
                if lock != nil {
                    Button("解锁\(locked)") { layout.setSizeLock(nil, on: divider.id, available: available) }
                } else {
                    Button("锁定\(first)") { layout.setSizeLock(.first, on: divider.id, available: available) }
                    Button("锁定\(second)") { layout.setSizeLock(.second, on: divider.id, available: available) }
                    Button("均分") { layout.equalize(divider.id) }
                }
            }
            .help(lock == nil ? "拖动调整，双击均分，右键锁定尺寸" : "\(locked)已锁定，右键解锁")
            .accessibilityElement()
            .accessibilityIdentifier("paneDivider")
            .accessibilityLabel(horizontal ? "调整分栏宽度" : "调整分栏高度")
            .accessibilityValue(lock == nil ? Double(share).formatted(.percent.precision(.fractionLength(0))) : "\(locked)已锁定")
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 0.05 : -0.05
                layout.resize(divider.id, to: share + step, available: available)
            }
    }
}
