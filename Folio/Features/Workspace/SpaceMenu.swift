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
                    Label { Text(space.name) } icon: { space.menuIcon }
                }
                .labelStyle(.titleAndIcon)
                .keyboardShortcut(shortcut(space.effectiveShortcut))
            }
        } header: {
            if showsHeading { Text("工作空间") }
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
