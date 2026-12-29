import SwiftUI

struct SpaceMenu: View {
    let spaces: SpaceSwitcher
    var usesShortcuts = false

    var body: some View {
        ForEach(spaces.store.spaces) { space in
            let current = space.id == spaces.session.space.id
            Button(space.name, systemImage: current ? "checkmark" : space.icon) {
                spaces.activate(space.id)
            }
            .keyboardShortcut(usesShortcuts ? shortcut(space.effectiveShortcut) : nil)
            .accessibilityAddTraits(current ? .isSelected : [])
        }
        Divider()
        Button("新建工作空间…", systemImage: "plus") {
            spaces.edit = .init(original: nil)
        }
        Button("编辑当前空间…", systemImage: "pencil") {
            spaces.edit = .init(original: spaces.session.space)
        }
        Toggle("在侧栏显示空间切换器", isOn: Binding(
            get: { SettingsStore.shared.active[.sidebarWorkspace] == .flag(true) },
            set: { visible in
                do { try SettingsStore.shared.update([.sidebarWorkspace: .flag(visible)]) }
                catch { spaces.failure = error.localizedDescription }
            }
        ))
    }

    private func shortcut(_ value: String?) -> KeyboardShortcut? {
        guard let value, SpaceConfiguration.shortcuts.contains(value), let key = value.last else { return nil }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: [.control, .command])
    }
}

extension SpaceConfiguration {
    static let colors: [(key: String, name: String, tint: Color)] = [
        ("blue", "蓝色", .blue), ("green", "绿色", .green), ("orange", "橙色", .orange),
        ("purple", "紫色", .purple), ("red", "红色", .red)
    ]

    var tint: Color { Self.colors.first { $0.key == color }?.tint ?? .accentColor }
}
