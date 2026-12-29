import SwiftUI

extension MenuShortcuts {
    /// A directory in the tree or pins must be the one the keyboard would open.
    var openDirectory: BrowserItem? {
        let browser = context.browser
        guard browser.selectionIsCurrent else { return nil }
        let item = browser.selectionMode.separatesFocus ? browser.focusedItem
            : (browser.selectedCount == 1 ? browser.selectedItems.first : nil)
        return item?.destination != nil ? item : nil
    }
}

struct ContextMenuButton: View {
    let title: String
    let shortcut: MenuShortcut?
    var role: ButtonRole?
    let perform: () -> Void

    var body: some View {
        Button(title.menuTitle(with: shortcut), role: role, action: perform)
            .menuShortcut(shortcut)
    }
}

/// Shared by tab menus and the native title bar's breadcrumb menu.
struct ContextMenuButtons: View {
    struct Item {
        let title: String
        let enabled: Bool
        let shortcut: MenuShortcut?
        let perform: () -> Void

        init(_ title: String, enabled: Bool = true, shortcut: MenuShortcut? = nil, perform: @escaping () -> Void) {
            self.title = title
            self.enabled = enabled
            self.shortcut = enabled ? shortcut : nil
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
            ContextMenuButton(title: item.title, shortcut: item.shortcut, perform: item.perform)
                .disabled(!item.enabled)
        }
    }
}
