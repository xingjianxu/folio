#if os(macOS)
import SwiftUI

struct VisibilityCommands: Commands {
    @FocusedValue(PaneLayout.self) private var layout

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            let browser = layout?.activePane.browser
            Toggle("显示隐藏项目", isOn: Binding(
                get: { browser?.showsHiddenItems == true },
                set: { _ in browser?.toggleHiddenItems() }
            ))
            .keyboardShortcut(SettingsStore.shared.active.shortcut(for: .toggleHiddenItems))
            .disabled(browser?.directory == nil)
        }
    }
}
#endif
