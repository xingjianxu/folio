#if os(macOS)
import AppKit

extension BrowserOutline {
    func columnMenu() -> NSMenu? {
        guard let source, let layout = source.columns else { return nil }
        let browser = source.browser
        let project = browser.inspectorProjectScope
        let enabled = layout.canEdit(in: browser)
        let selected = Set(layout.columns.map(\.field))
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.allowsContextMenuPlugIns = false

        // The same outline can be reused for a different tab while a menu
        // is tracking. Always operate on the original pane and snapshot.
        func action(_ title: String, _ edit: @escaping () throws -> Void) -> NSMenuItem {
            ActionItem(title, enabled: enabled) { [weak self] in
                guard let current = self?.source, current.browser === browser else { return }
                do {
                    guard current.columns?.columns == layout.columns, browser.inspectorProjectScope == project,
                          !browser.isArchiveListing || browser.archiveOwner?.archive?.list === browser
                    else { throw SavedViewStore.Problem.invalidSource }
                    try edit()
                } catch {
                    current.columnError?(error.localizedDescription)
                }
            }
        }

        func choice(_ column: FileTableColumn, fields: [AttributeDefinitionRecord] = []) -> NSMenuItem {
            let title = column.fileColumn?.title(in: fields) ?? layout.titles[column.field] ?? ""
            let item = action(title) { try layout.toggle(column.field, in: browser, fields: fields) }
            item.state = selected.contains(column.field) ? .on : .off
            return item
        }

        // None of these actions has a matching BrowserCommand shortcut.
        let name = NSMenuItem(title: "名称", action: nil, keyEquivalent: "")
        name.state = .on
        name.isEnabled = false
        menu.addItem(name)
        for column in layout.choices() { menu.addItem(choice(column)) }

        if layout.supportsAttributes {
            let attributes = NSMenu(title: "属性列")
            attributes.autoenablesItems = false
            attributes.allowsContextMenuPlugIns = false
            menu.addItem(.separator())
            menu.addItem(withTitle: attributes.title, action: nil, keyEquivalent: "").submenu = attributes

            func populate(_ submenu: NSMenu, fields: [AttributeDefinitionRecord], message: String? = nil) {
                submenu.removeAllItems()
                let known = Set(fields.map(\.id))
                for column in layout.columns {
                    if let id = column.fileColumn?.attributeID, !known.contains(id) {
                        submenu.addItem(choice(column, fields: fields))
                    }
                }
                for column in layout.choices(fields: fields) where column.fileColumn?.attributeID != nil {
                    submenu.addItem(choice(column, fields: fields))
                }
                if let message {
                    submenu.addItem(withTitle: message, action: nil, keyEquivalent: "").isEnabled = false
                }
            }

            if let information = browser.localFiles?.context.information,
               let sample = browser.visibleItems.first(where: { $0.resource?.capabilities.read == true })?.resource {
                attributes.addItem(withTitle: "正在读取属性…", action: nil, keyEquivalent: "").isEnabled = false
                Task { [weak attributes] in
                    do {
                        let fields = try await information.listColumnFields(for: sample, project: project)
                        guard let attributes else { return }
                        populate(attributes, fields: fields)
                    } catch {
                        guard let attributes else { return }
                        populate(attributes, fields: [], message: "无法读取属性")
                    }
                }
            } else {
                populate(attributes, fields: [], message: "显示可读文件后可添加属性列")
            }
        }
        menu.addItem(.separator())
        menu.addItem(action("恢复默认") { try layout.reset(in: browser) })
        return menu
    }
}
#endif
