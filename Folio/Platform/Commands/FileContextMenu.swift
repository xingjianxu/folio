#if os(macOS)
import AppKit
import SwiftUI

/// Use AppKit's contextual Services requestor and Option alternates. Keep
/// the native outline in charge of selection and keyboard focus.
struct FileContextMenu: NSViewRepresentable {
    let browser: BrowserState
    var viewport: BrowserViewport?
    var listHasFocus = false
    var gridItems: [(item: BrowserItem, frame: CGRect)]?
    var preview: ((BrowserItem.ID) -> Void)?
    @Environment(PaneDropSurface.self) private var surface: PaneDropSurface?
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @Environment(\.favoriteDestination) private var favoriteDestination
    @Environment(FavoritePresentation.self) private var favorites: FavoritePresentation?
    @Environment(CommandPresentation.self) private var presentation: CommandPresentation?

    // Each pane monitors the entire window. During a split the empty-folder
    // overlay can still cover a neighbouring list. It must never turn a hit
    // on that table (including an archive list) into its own background menu.
    func acceptsHit(in table: NSTableView?) -> Bool {
        guard browser.archive == nil else { return false }
        guard gridItems == nil, let viewport else { return table == nil }
        return table != nil && viewport.table === table
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .rightMouseDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp
        ]) { [weak view] event in
            if event.type == .leftMouseDragged || event.type == .leftMouseUp {
                if view?.trackMemberDrag(event) == true { return nil }
                guard let view, view.stroke != nil else { return event }
                view.trackStroke(event)
                return nil
            }
            view?.memberPress = nil
            view?.stroke = nil
            let secondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            guard secondary || event.clickCount == 1, let view else { return event }
            // A new sequence invalidates the previous press even if it starts outside this pane.
            let outline = view.source?.viewport?.table as? BrowserOutline
            outline?.cancelSingleClick()
            guard let window = view.window, event.window === window, window.attachedSheet == nil,
                  view.visibleRect.contains(view.convert(event.locationInWindow, from: nil)),
                  let source = view.source, let content = window.contentView else { return event }
            let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil)
                                      ?? event.locationInWindow)
            if !secondary, hit is FileDisclosure.Button { return event }
            let table = hit?.enclosingScrollView?.documentView as? NSTableView
            // Empty folders can extend beneath SwiftUI's sidebar and overlays.
            guard table?.containsFilePoint(event.locationInWindow) != false, source.acceptsHit(in: table),
                  source.favorites?.pointerInside.isEmpty != false else { return event }
            if !secondary, source.gridItems != nil, !source.browser.isArchiveListing { return event }
            if !secondary, source.gridItems == nil, let outline {
                let row = outline.row(at: outline.convert(event.locationInWindow, from: nil))
                outline.prepareSingleClick(at: row, tabLayout: event.modifierFlags.opensDirectoryTab ? source.layout : nil)
                if source.browser.selectionMode != .professional, source.browser.resultSelection == nil {
                    return event
                }
            }
            if source.viewport == nil, hit?.enclosingScrollView != nil, source.browser.collectionID != nil {
                return event
            }
            var item: BrowserItem?
            if source.gridItems != nil {
                item = view.gridItem(at: event.locationInWindow)
                if !secondary {
                    if let item { view.memberPress = (event.locationInWindow, item) }
                    return event
                }
                if item == nil, !source.browser.isArchiveListing { return event }
            } else if let table {
                let point = table.convert(event.locationInWindow, from: nil)
                let index = table.row(at: point)
                guard let display = (table as? BrowserOutline)?.source, display.browser === source.browser,
                      let hit = display.pointerHit(at: index) else { return event }
                item = hit.item
                // A click on an already selected row can leave AppKit's
                // selection unchanged, especially after dismissing a sheet.
                // An unmodified click exits the virtual selection explicitly.
                if !secondary, source.browser.selectionMode == .standard,
                   display.listing === source.browser.listing, source.browser.resultSelection != nil,
                   event.modifierFlags.intersection([.command, .shift, .option]).isEmpty,
                   let item, source.browser.isSelected(item.id) {
                    source.browser.select([item.id], focus: item.id)
                    return event
                }
                // Reserve only the leading mark for painting. The file name
                // and all other columns keep the normal file drag behavior.
                if !secondary, source.browser.selectionMode == .professional,
                   display.hitsSelectionControl(at: point),
                   display.listing === source.browser.listing, let item,
                   let stroke = SelectionStroke(browser: source.browser, row: display.filePosition(at: index), item: item) {
                    outline?.cancelSingleClick()
                    if let layout = source.layout, let pane = layout.pane(showing: source.browser.archiveOwner ?? source.browser) {
                        layout.activate(pane)
                    }
                    window.makeFirstResponder(table)
                    view.strokeBrowser = source.browser
                    view.stroke = stroke
                    return nil
                }
            }
            guard secondary else { return event }
            guard let target = ContextMenuTarget(browser: source.browser, item: item, layout: source.layout,
                                                 presentation: source.presentation) else { return event }
            // Member actions must never reach local file commands, Services or pointer mappings.
            if source.browser.isArchiveListing {
                view.showMenu(event, target: target)
                return nil
            }
            let profile = SettingsStore.shared.active
            if event.modifierFlags.contains(.option), profile[.pointerGestures] == .flag(true),
               window.isKeyWindow, !ShortcutInput.protectsInput(in: window), target.isCurrent {
                let scope = PointerMappings.Scope(active: target.isSource, item: item)
                if view.trackGesture(event, scope: scope, target: target, profile: profile,
                                     layout: source.layout) { return nil }
            } else if item != nil, let outline,
                      outline.prepareSecondaryDrag(event, target: target) {
                return event
            }
            view.showMenu(event, target: target)
            return nil
        }
        return view
    }

    func updateNSView(_ view: Host, context: Context) {
        view.source = self
        view.browser = browser
        viewport?.dragSource = view
        surface?.browser = browser
        surface?.viewport = viewport
    }

    static func dismantleNSView(_ view: Host, coordinator: ()) {
        if view.source?.viewport?.dragSource === view { view.source?.viewport?.dragSource = nil }
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class Host: FileDragView, @MainActor NSServicesMenuRequestor {
        var monitor: Any?
        var source: FileContextMenu?
        var target: ContextMenuTarget?
        var stroke: SelectionStroke?
        weak var strokeBrowser: BrowserState?
        var memberPress: (point: NSPoint, item: BrowserItem)?

        func trackStroke(_ event: NSEvent) {
            defer { if event.type == .leftMouseUp { stroke = nil } }
            guard let source, let table = source.viewport?.table as? BrowserOutline,
                  table.window === event.window, source.browser === strokeBrowser,
                  table.containsFilePoint(event.locationInWindow),
                  let display = table.source, display.browser === source.browser,
                  display.listing === source.browser.listing else { return }
            let row = table.row(at: table.convert(event.locationInWindow, from: nil))
            stroke?.extend(to: display.filePosition(at: row), in: source.browser,
                           itemAtRow: { display.item(at: $0 + display.copyRows.count) },
                           skipsGroupHeaders: display.groups != nil)
        }

        func gridItem(at location: NSPoint) -> BrowserItem? {
            var point = convert(location, from: nil)
            guard visibleRect.contains(point) else { return nil }
            if !isFlipped { point.y = bounds.height - point.y }
            return source?.gridItems?.first(where: { $0.frame.contains(point) })?.item
        }

        func showMenu(_ event: NSEvent, target: ContextMenuTarget) {
            let menu = FileMenu(target: target, preview: source?.preview,
                                shortcuts: window?.isKeyWindow == true ? .current : nil,
                                listHasFocus: source?.listHasFocus == true,
                                favoriteDestination: source?.favoriteDestination).makeMenu()
            guard !menu.items.isEmpty else { return }
            self.target = menu.allowsContextMenuPlugIns ? target : nil
            let outline = source?.gridItems == nil ? source?.viewport?.table as? BrowserOutline : nil
            outline?.menuRows = FileMenuRows(target)
            defer {
                outline?.menuRows = nil
                self.target = nil
            }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                     returnType: NSPasteboard.PasteboardType?) -> Any? {
            guard sendType == .fileURL, returnType == nil, target?.urls != nil else { return nil }
            return self
        }

        func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
            guard types.contains(.fileURL), let urls = target?.urls else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects(urls as [NSURL])
        }
    }
}

extension NSMenu {
    func addActions(from layout: ContextMenuLayout, items: (ContextAction) -> [NSMenuItem]) {
        let blocks = layout.blocks(enabled: { $0.isEnabled }, items: items)
        for block in blocks {
            if block.divider { addItem(.separator()) }
            let destination: NSMenu
            if block.group == .main {
                destination = self
            } else {
                destination = NSMenu()
                destination.autoenablesItems = false
                addItem(withTitle: block.group.title, action: nil, keyEquivalent: "").submenu = destination
            }
            for item in block.items { destination.addItem(item) }
        }
    }
}

@MainActor
struct FileMenu {
    let target: ContextMenuTarget
    let preview: ((BrowserItem.ID) -> Void)?
    var shortcuts: MenuShortcuts?
    var listHasFocus = false
    var favoriteDestination: FavoriteDestination?
    var applications: @MainActor (URL) -> (preferred: URL?, candidates: [URL]) = { url in
        let workspace = NSWorkspace.shared
        return (workspace.urlForApplication(toOpen: url), workspace.urlsForApplications(toOpen: url))
    }

    func makeMenu(settings: ContextMenuSettings = SettingsStore.shared.active.contextMenus) -> NSMenu {
        if target.context.browser.isArchiveListing { return archiveMenu() }
        let layout = settings[target.menuScope]
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.allowsContextMenuPlugIns = layout.services
        let items = target.items
        if let result = target.result {
            menu.addItem(.sectionHeader(title: "已选择 \(result.count) 项"))
        } else if let first = items.first {
            menu.addItem(.sectionHeader(title: items.count == 1 ? first.name : "已选择 \(items.count) 项"))
        }
        let selection = CopyAsSelection(items: items, location: target.context.browser.currentLocation)
        if target.context.browser.showsRecentFiles, let selection {
            if items.count == 1, let resource = items.first?.resource {
                menu.addItem(ActionItem("前往原位置", enabled: target.isCurrent) {
                    if target.isCurrent { target.context.browser.locateReferencedResource(resource) }
                })
            }
            menu.addItem(actionItem("复制路径", .window(.copyAs(.path)), enabled: target.isCurrent && selection.supports(.path)) {
                if target.isCurrent { selection.copy(.path) }
            })
            menu.addItem(.separator())
        }
        menu.addActions(from: layout) { menuItems($0, selection: selection) }
        return menu
    }

    private func menuItems(_ action: ContextAction, selection: CopyAsSelection?) -> [NSMenuItem] {
        let context = target.context
        let browser = context.browser
        switch action {
        case .favorite:
            guard let favoriteDestination else { return [] }
            func resources() -> [FavoriteResource]? {
                if let result = target.result {
                    guard result.count == 1 else { return nil }
                    return FavoriteResource.keyboardTarget(in: browser).map { [$0] }
                }
                if target.items.isEmpty { return FavoriteResource.directory(in: browser).map { [$0] } }
                return FavoriteResource.selection(in: browser, items: target.items)
            }
            guard let captured = resources(), let resource = captured.first else { return [] }
            let change = captured.count == 1 ? favoriteDestination.change(for: resource) : nil
            let item = ActionItem(change?.title ?? action.title, enabled: target.isCurrent) {
                guard target.isCurrent, resources() == captured else { return }
                if let change { favoriteDestination.toggle(resource, expecting: change) }
                else { favoriteDestination.add(captured) }
            }
            if change != nil, let shortcuts, target.isSource, shortcuts.context.browser === browser,
               FavoriteResource.keyboardTarget(in: browser) == resource {
                item.applyShortcut(shortcuts.hint(for: .window(.toggleFavorite)))
            }
            item.image = NSImage(systemSymbolName: change?.symbol ?? "star", accessibilityDescription: nil)
            return [item]
        case .openWith: return [openWithMenu()]
        case .quickZIP, .compressFiles:
            guard target.isSource, browser.localFiles != nil, target.urls != nil else { return [] }
            if action == .quickZIP {
                // The existing ZIP shortcut uses the pane destination and never copies.
                let item = ActionItem(action.title, enabled: true) {
                    guard target.isCurrent else { return }
                    QuickZIP.shared.start(target.items, in: browser)
                }
                item.image = NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil)
                item.toolTip = "将 ZIP 存到下载文件夹并复制到剪贴板"
                return [item]
            }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for format in [ArchiveFormat.zip, .seven] {
                let command = BrowserCommand.window(format == .zip ? .zip : .sevenZip)
                menu.addItem(actionItem("快速压缩为 " + format.title, command) {
                    guard target.isCurrent else { return }
                    browser.quickArchive(target.items, format: format, layout: context.layout)
                })
            }
            menu.addItem(actionItem("自定义压缩…", .window(.compress)) {
                guard target.isCurrent else { return }
                browser.prepareArchive(.create(target.items), layout: context.layout)
            })
            let item = NSMenuItem(title: action.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            item.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)
            return [item]
        case .preview:
            guard let first = target.items.first, target.isSource, let preview else { return [] }
            return [actionItem(action.title, .window(.preview), enabled: target.urls != nil) {
                guard target.urls != nil else { return }
                preview(first.id)
            }]
        case .copyPath:
            let hasPath = browser.currentLocation?.nativeDirectoryPath != nil
            return [actionItem(action.title, .window(.copyFolder), enabled: target.isCurrent && hasPath) {
                if target.isCurrent, let path = browser.currentLocation?.nativeDirectoryPath {
                    PathClipboard.copy(path)
                }
            }]
        case .copyName, .copyAs:
            guard let selection else { return [] }
            return copyItems(action, selection: selection)
        case .delete: return deleteItems()
        case .collect where context.presentation?.shelf == nil: return []
        default: break
        }
        guard let command = action.command else { return [] }
        let label = command.result(in: context.layout)
        let title = switch command {
        case .open where target.menuScope == .directory: "打开文件夹"
        case .toggleHiddenItems, .refresh: action.title
        case .name, .transfer: label.title + "…"
        default: label.title
        }
        let item = actionItem(title, command, enabled: target.allows(command)) {
            target.perform(command)
        }
        item.image = NSImage(systemSymbolName: label.symbol, accessibilityDescription: nil)
        if action == .hiddenItems { item.state = browser.showsHiddenItems ? .on : .off }
        return [item]
    }

    private func deleteItems() -> [NSMenuItem] {
        func item(_ command: BrowserCommand, title: String) -> ActionItem {
            let item = ActionItem(title, enabled: target.allows(command)) { target.perform(command) }
            if item.isEnabled, let shortcut = hint(for: command) {
                item.applyShortcut(.sequence(shortcut.title))
            }
            let symbol = command.result(in: target.context.layout).symbol
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }
        let normal = item(.delete, title: target.deletionTitle)
        let permanent = item(.permanentDelete, title: "永久删除…")
        permanent.useShiftAlternate(after: normal)
        return [normal, permanent]
    }

    private func actionItem(_ title: String, _ command: BrowserCommand, enabled: Bool = true,
                            handler: @escaping () -> Void) -> ActionItem {
        let item = ActionItem(title, enabled: enabled, handler: handler)
        if enabled { item.applyShortcut(hint(for: command)) }
        return item
    }

    private func hint(for command: BrowserCommand) -> MenuShortcut? {
        let browser = target.context.browser
        guard let shortcuts, target.isSource, shortcuts.context.browser === browser else { return nil }
        // The menu can act on an unselected row without moving keyboard focus.
        // Only opening and previewing can follow a lead row independently.
        switch command {
        case .window(.preview, _):
            guard let id = target.items.first?.id else { return nil }
            let configured = browser.quickLookTarget == id ? shortcuts.hint(for: command) : nil
            if configured == nil, listHasFocus, browser.selectionMode == .professional, browser.focusedID == id {
                return .single(KeyboardShortcut(.space, modifiers: .shift))
            }
            return configured
        case .openDirectory:
            guard shortcuts.context.layout === target.context.layout,
                  target.items.first?.id == DirectoryOpen.keyboardItem(in: browser)?.id else { return nil }
        case .open:
            // In checkbox/professional mode Open follows focus, but Open Archive
            // still follows the checked file, just like a click on that archive.
            let followsHit = browser.selectionMode.separatesFocus
                ? target.items.count == 1 && target.items.first?.id == browser.focusedID
                : targetsSelection
            var commands: [BrowserCommand] = followsHit ? [.open] : []
            if targetsSelection, target.items.count == 1, let item = target.items.first,
               item.destination == nil, let resource = item.resource,
               resource.address.local.kind == .file, resource.archiveSuffix != nil {
                commands.append(.window(.openArchive))
            }
            return shortcuts.hint(forAny: commands)
        case .name(.newFolder):
            // The blank-area action explicitly omits the move-selection option.
            guard browser.selectedIDs.isEmpty else { return nil }
        case .transfer:
            guard shortcuts.context.target === target.context.target,
                  shortcuts.context.presentation === target.context.presentation,
                  target.result != nil || targetsSelection else { return nil }
        case .collect:
            guard shortcuts.context.presentation?.shelf === target.context.presentation?.shelf,
                  targetsSelection else { return nil }
        default:
            if !target.items.isEmpty && !targetsSelection { return nil }
        }
        return shortcuts.hint(for: command)
    }

    // ContextMenuTarget captures the entire selection exactly when the hit is inside it.
    private var targetsSelection: Bool {
        guard let first = target.items.first else { return false }
        return target.context.browser.selectedIDs.contains(first.id)
    }

    private func copyItems(_ action: ContextAction, selection: CopyAsSelection) -> [NSMenuItem] {
        let available = target.isCurrent
        func copyItem(_ format: CopyAsFormat, title: String? = nil) -> NSMenuItem {
            let item = ActionItem(title ?? format.rawValue, enabled: available && selection.supports(format)) {
                if target.isCurrent { selection.copy(format) }
            }
            if item.isEnabled, let hint = hint(for: .window(.copyAs(format))) {
                // AppKit groups the name/path pair by identical key equivalents.
                // Reserve their modifier masks for Option, even after custom remapping.
                if action == .copyName, case .single(let key) = hint {
                    item.applyShortcut(.sequence(ShortcutNotation.title(key)))
                } else {
                    item.applyShortcut(hint)
                }
            }
            return item
        }
        if action == .copyName {
            let paths = copyItem(.path, title: "复制完整路径")
            paths.keyEquivalentModifierMask = .option
            paths.isAlternate = true
            return [copyItem(.name, title: action.title), paths]
        }
        let formats = NSMenu()
        formats.autoenablesItems = false
        for format in CopyAsFormat.allCases { formats.addItem(copyItem(format)) }
        formats.addItem(.separator())
        let lists = NSMenu()
        lists.autoenablesItems = false
        for format in CopyListFormat.allCases {
            lists.addItem(actionItem(format.title, .window(.copyList(format)), enabled: available) {
                if target.isCurrent { selection.copyList(format) }
            })
        }
        formats.addItem(withTitle: "文件名列表", action: nil, keyEquivalent: "").submenu = lists
        let presets = CopyPresetStore.shared.presets
        if !presets.isEmpty {
            let saved = NSMenu()
            saved.autoenablesItems = false
            for preset in presets {
                saved.addItem(actionItem(preset.name, .window(.copyPreset, preset.id.uuidString),
                                         enabled: available && preset.supports(selection)) {
                    if target.isCurrent { selection.copyPreset(preset) }
                })
            }
            formats.addItem(withTitle: "已存预设", action: nil, keyEquivalent: "").submenu = saved
        }
        formats.addItem(actionItem("管理格式预设…", .window(.editCopy), enabled: available) {
            if target.isCurrent { selection.editPresets() }
        })
        let copyAs = NSMenuItem(title: "复制为", action: nil, keyEquivalent: "")
        copyAs.submenu = formats
        copyAs.isEnabled = available
        return [copyAs]
    }

    private func openWithMenu() -> NSMenuItem {
        let choices = OpenWithMenu()
        choices.autoenablesItems = false
        let recent = BrowserOpen.shared.recentApplications
        if target.items.count == 1, target.items.first?.kind == .file {
            choices.delegate = choices
            choices.load = { [target, applications] menu in
                guard target.allows(.open), let url = target.urls?.first else { return }
                let (preferred, candidates) = applications(url)
                let apps = candidates.filter { !recent.contains($0) }
                for (index, app) in apps.enumerated() {
                    let label = app.deletingPathExtension().lastPathComponent + (app == preferred ? "（默认）" : "")
                    menu.insertItem(ActionItem(label) { target.perform(.open, openWith: .application(app)) }, at: index)
                }
                if !apps.isEmpty { menu.insertItem(.separator(), at: apps.count) }
            }
        }
        if !recent.isEmpty {
            choices.addItem(.sectionHeader(title: "最近使用的应用"))
            for url in recent {
                choices.addItem(ActionItem(url.deletingPathExtension().lastPathComponent) {
                    target.perform(.open, openWith: .application(url))
                })
            }
            choices.addItem(.separator())
        }
        choices.addItem(actionItem("其他应用…", .window(.chooseApplication), enabled: target.allows(.open)) {
            target.perform(.open, openWith: .chooseApplication)
        })
        let item = NSMenuItem(title: "打开方式", action: nil, keyEquivalent: "")
        item.submenu = choices
        item.isEnabled = target.allows(.open)
        return item
    }
}

// AppKit requests submenu content on demand and holds its delegate weakly.
// Consume the lookup once per context menu, even if tracking re-enters it.
private final class OpenWithMenu: NSMenu, NSMenuDelegate {
    var load: ((NSMenu) -> Void)?

    func menuNeedsUpdate(_ menu: NSMenu) {
        let populate = load
        load = nil
        populate?(menu)
    }
}

final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("Programmatic menu item") }

    @objc private func run() { handler() }
}
#endif
