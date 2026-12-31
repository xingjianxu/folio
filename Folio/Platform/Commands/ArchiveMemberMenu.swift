#if os(macOS)
import SwiftUI

extension FileMenu {
    /// The list supplies the hit and checked set, while commands belong to the enclosing pane.
    func archiveMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.allowsContextMenuPlugIns = false
        let list = target.context.browser
        guard let owner = list.archiveOwner, let session = owner.archive, session.list === list else { return menu }
        let layout = target.owningLayout
        let current = {
            owner.archive === session && session.canActOnMembers && owner.archivePlan == nil && target.isCurrent
        }
        guard current() else { return menu }
        let shortcuts = shortcuts.flatMap { snapshot in
            snapshot.context.browser === owner && snapshot.context.layout === layout ? snapshot : nil
        }
        func add(_ title: String, _ hint: MenuShortcut?, enabled: Bool = true, perform: @escaping () -> Void) {
            let item = ActionItem(title, enabled: enabled) {
                guard enabled, current() else { return }
                perform()
            }
            item.applyShortcut(hint)
            menu.addItem(item)
        }
        if target.items.isEmpty {
            guard let layout, layout.activePane.browser === owner else { return menu }
            add("解压全部…", shortcuts?.hint(for: .window(.extractAll))) {
                owner.performArchive(.extractAll, layout: layout, shelf: nil)
            }
            if session.canEdit {
                add("添加文件或文件夹…", shortcuts?.hint(for: .window(.addMembers))) {
                    owner.performArchive(.addMembers, layout: layout, shelf: nil)
                }
            }
            return menu
        }

        let members = target.items.compactMap(\.resource)
        guard members.count == target.items.count, let first = members.first else { return menu }
        let single = members.count == 1
        let selected = Set(target.items.map(\.id)) == session.selection
        let checked = selected ? shortcuts : nil
        menu.addItem(.sectionHeader(title: single ? first.displayName : "已选择 \(members.count) 项"))
        if single {
            let focused = session.openTarget == first
            let enter = first.capabilities.list || first.archiveSuffix != nil
            if first.capabilities.read {
                let hint = focused && enter ? shortcuts?.hint(for: .open) : nil
                add(first.capabilities.list ? "进入文件夹" : "作为压缩包打开", hint) {
                    owner.navigateArchive(session) {
                        guard current() else { return }
                        try await session.enter(first)
                    }
                }
            }
            if !first.capabilities.list {
                var commands: [BrowserCommand] = selected ? [.window(.previewMember)] : []
                if focused { commands.append(.window(.preview)) }
                var hint = shortcuts?.hint(forAny: commands)
                if hint == nil, focused, !enter { hint = shortcuts?.hint(for: .open) }
                let local = KeyboardShortcut(.space, modifiers: .shift)
                if hint == nil, focused, listHasFocus, list.selectionMode == .professional,
                   shortcuts?.allowsLocalKey(local) == true { hint = .single(local) }
                add("预览", hint, enabled: first.capabilities.read) {
                    owner.activateMember(first, preview: true)
                }
            }
            menu.addItem(.separator())
        }
        add("提取所选…", checked?.hint(for: .window(.extract)), enabled: members.allSatisfy(\.capabilities.read)) {
            owner.prepareArchive(.extract(members, root: nil), layout: layout?.activePane.browser === owner ? layout : nil)
        }
        if session.canEdit, members.allSatisfy(\.capabilities.write) {
            menu.addItem(.separator())
            if single {
                add("重命名成员…", checked?.hint(forAny: [.window(.renameMember), .name(.rename)])) {
                    owner.prepareArchive(.rename(first))
                }
            }
            add("从压缩包移除…", checked?.hint(for: .window(.removeMembers))) {
                owner.prepareArchive(.remove(members))
            }
        }
        return menu
    }
}
#endif
