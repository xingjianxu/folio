import SwiftUI

struct SelectionModePicker: View {
    let pane: PaneState
    var shortcuts: MenuShortcuts?

    private var selection: Binding<BrowserSelectionMode?> {
        Binding(
            get: { pane.selectionOverride },
            set: {
                pane.selectionOverride = $0
                pane.browser.listFocusRequest = UUID()
            }
        )
    }

    private var hints: [WindowAction: MenuShortcut] {
        guard let shortcuts, shortcuts.context.layout?.activePane === pane else { return [:] }
        var result: [WindowAction: MenuShortcut] = [:]
        result[.setModeDefault] = shortcuts.hint(for: .window(.setModeDefault))
        for mode in BrowserSelectionMode.allCases {
            result[.mode(mode)] = shortcuts.hint(for: .window(.mode(mode)))
        }
        return result
    }

    var body: some View {
        let follow = "跟随空间（\(pane.spaceSelectionMode.title)）"
        let shortcuts = hints
        if !shortcuts.isEmpty {
            // Each context-menu choice can have its own key, unlike the picker itself.
            choice(follow, mode: nil, hint: shortcuts[.setModeDefault])
            ForEach(BrowserSelectionMode.allCases, id: \.self) { mode in
                choice(mode.title, mode: mode, hint: shortcuts[.mode(mode)])
            }
        } else {
            Picker("选择模式", selection: selection) {
                Text(follow).tag(BrowserSelectionMode?.none)
                ForEach(BrowserSelectionMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(Optional(mode))
                }
            }
            .labelsHidden()
            .pickerStyle(.inline)
        }
        Divider()
        Text("专业选择 · 空格切换选中，⇧空格快速查看")
        Text("上下拖动行首圆圈可连续划选")
    }

    private func choice(_ title: String, mode: BrowserSelectionMode?, hint: MenuShortcut?) -> some View {
        Toggle(title.menuTitle(with: hint), isOn: Binding(
            get: { selection.wrappedValue == mode },
            set: { _ in selection.wrappedValue = mode }
        ))
        .menuShortcut(hint)
    }
}
