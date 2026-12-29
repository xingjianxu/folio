import SwiftUI

/// Shared by tab menus and the native title bar's breadcrumb menu.
struct ContextMenuButtons: View {
    struct Item {
        let title: String
        let enabled: Bool
        let perform: () -> Void

        init(_ title: String, enabled: Bool = true, perform: @escaping () -> Void) {
            self.title = title
            self.enabled = enabled
            self.perform = perform
        }
    }

    let scope: MenuScope
    let items: (ContextAction) -> [Item]

    var body: some View {
        let layout = SettingsStore.shared.active.contextMenus[scope]
        ForEach(layout.blocks(enabled: { $0.enabled }, items: items)) { block in
            if block.divider { Divider() }
            if block.group == .main {
                buttons(block.items)
            } else {
                Menu(block.group.title) { buttons(block.items) }
            }
        }
    }

    private func buttons(_ items: [Item]) -> some View {
        ForEach(items, id: \.title) { item in
            Button(item.title, action: item.perform)
                .disabled(!item.enabled)
        }
    }
}
