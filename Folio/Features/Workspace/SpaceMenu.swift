import SwiftUI

struct ToolbarSpaceSwitcher: View {
    let spaces: SpaceSwitcher
    let compact: Bool

    var body: some View {
        let current = spaces.session.space
        Menu {
            SpaceMenu(spaces: spaces, showsHeading: true)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: current.icon)
                    .foregroundStyle(current.tint)
                if !compact {
                    Text(current.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 80)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .menuIndicator(.visible)
        .accessibilityIdentifier("toolbarWorkspace")
        .accessibilityLabel("切换工作空间")
        .accessibilityValue(current.name)
        .help("切换工作空间 · \(current.name)，也可在命令中心输入 @")
    }
}

struct SpaceMenu: View {
    let spaces: SpaceSwitcher
    var showsHeading = false

    var body: some View {
        Section {
            ForEach(spaces.store.spaces) { space in
                Toggle(isOn: Binding(
                    get: { spaces.session.space.id == space.id },
                    set: { if $0 { spaces.activate(space.id) } }
                )) {
                    Label {
                        Text(space.group.map { "\($0.name) · \(space.name)" } ?? space.name)
                    } icon: {
                        if space.isPinned { Image(systemName: "pin.fill") } else { space.menuIcon }
                    }
                }
                .labelStyle(.titleAndIcon)
                .keyboardShortcut(shortcut(space.effectiveShortcut))
            }
        } header: {
            if showsHeading { Text("工作空间") }
        }
        Menu("整理当前空间", systemImage: "square.stack.3d.up") {
            let current = spaces.session.space
            Button(current.isPinned ? "取消固定工作空间" : "固定工作空间", systemImage: "pin") {
                spaces.togglePin()
            }
            Button("向前移动", systemImage: "arrow.up") { spaces.move(-1) }
                .disabled(spaces.neighbor(-1)?.isPinned != current.isPinned)
            Button("向后移动", systemImage: "arrow.down") { spaces.move(1) }
                .disabled(spaces.neighbor(1)?.isPinned != current.isPinned)
            Divider()
            Button("新建工作空间组…", systemImage: "folder.badge.plus") { spaces.beginGrouping() }
            ForEach(spaces.groups) { group in
                Button("移到「\(group.name)」") { spaces.setGroup(group) }
                    .disabled(group == current.group)
            }
            if current.group != nil {
                Button("移出工作空间组") { spaces.setGroup(nil) }
            }
        }
        let destinations = spaces.store.destinations(for: spaces.session)
        if !destinations.isEmpty {
            Menu("在其他窗口打开当前布局", systemImage: "macwindow.on.rectangle") {
                let layoutID = spaces.session.workspace.id
                ForEach(destinations) { target in
                    Button((target.exchanges ? "交换布局 · " : "移到 · ") + target.title) {
                        do { try spaces.store.moveLayout(layoutID, from: spaces.session, to: target) }
                        catch WindowSessionStore.Failure.busyWindow {
                            spaces.failure = "请先完成两个窗口中的编辑或确认操作，再移动布局。"
                        }
                        catch { spaces.failure = "无法移动布局。请检查窗口是否已切换或关闭。" }
                    }
                }
            }
        }
        Button("新建工作空间…", systemImage: "plus") {
            spaces.edit = .init(original: nil)
        }
        .labelStyle(.titleAndIcon)
        Button("编辑当前空间…", systemImage: "pencil") {
            spaces.edit = .init(original: spaces.session.space)
        }
        .labelStyle(.titleAndIcon)
    }

    private func shortcut(_ value: String?) -> KeyboardShortcut? {
        guard let value, SpaceConfiguration.shortcuts.contains(value), let key = value.last else { return nil }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: [.control, .command])
    }
}

extension SpaceConfiguration {
    // Native menu items don't inherit a SwiftUI image's foreground style.
    fileprivate var menuIcon: Image {
        if let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [NSColor(tint)])) {
            return Image(nsImage: symbol).renderingMode(.original)
        }
        return Image(systemName: "square.stack.3d.up")
    }

    static let colors: [(key: String, name: String, tint: Color)] = [
        ("blue", "蓝色", .blue), ("green", "绿色", .green), ("orange", "橙色", .orange),
        ("purple", "紫色", .purple), ("red", "红色", .red)
    ]

    var tint: Color { Self.colors.first { $0.key == color }?.tint ?? .accentColor }
}
