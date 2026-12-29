import Foundation

/// A secondary click inside the selection uses all selected items. Outside
/// it, only the clicked row is eligible. Blank space never inherits a selection.
@MainActor
struct ContextMenuTarget {
    let context: CommandContext
    let items: [BrowserItem]
    let isSource: Bool
    let result: BrowserResultSelection?
    private let owningLayout: PaneLayout?
    private let stillCurrent: () -> Bool

    init?(browser: BrowserState, item: BrowserItem?, layout: PaneLayout?, presentation: CommandPresentation?) {
        guard let directory = browser.directory else { return nil }
        owningLayout = layout
        isSource = layout == nil || layout?.activePane.browser === browser
        if let layout, let presentation, isSource {
            context = CommandContext(layout: layout, presentation: presentation)
        } else {
            // A secondary click in the inactive pane must not reverse a transfer.
            context = CommandContext(browser: browser)
        }
        let selected = browser.selectedIDs
        let selection = browser.resultSelection
        let includesSelection = item.map { selected.contains($0.id) } ?? false
        if let item {
            result = browser.isSelected(item.id) ? selection : nil
            if result != nil {
                items = []
            } else if includesSelection {
                items = browser.selectedItems
                guard items.count == selected.count else { return nil }
            } else {
                items = [item]
            }
        } else {
            result = nil
            items = []
        }

        let active = layout?.activePane.browser
        let target = layout?.targetPane?.browser
        let otherLocation = target?.currentLocation
        let otherID = target?.directory?.resource?.id
        let location = directory.location
        let folderID = directory.resource?.id
        stillCurrent = { [items] in
            guard presentation?.showsCenter != true, presentation?.transfer == nil,
                  layout?.activePane.browser === active, layout?.targetPane?.browser === target,
                  target?.currentLocation == otherLocation, target?.directory?.resource?.id == otherID,
                  browser.currentLocation == location, browser.directory?.resource?.id == folderID,
                  browser.resultSelection == selection, browser.selectedIDs == selected else { return false }
            guard let item else { return true }
            guard browser.visibleItems.contains(where: { $0.id == item.id && $0.resource == item.resource })
            else { return false }
            return !includesSelection || browser.selectedItems.elementsEqual(items) {
                $0.id == $1.id && $0.resource == $1.resource
            }
        }
    }

    var isCurrent: Bool { stillCurrent() && context.acceptsCommands && context.hasDirectory }

    var urls: [URL]? {
        guard isCurrent, !items.isEmpty, let source = context.browser.currentLocation?.fileLocation?.source else {
            return nil
        }
        return try? items.map { try $0.localURL(from: source) }
    }

    var deletionTitle: String {
        if items.allSatisfy(\.canMoveToTrash) { return "移入废纸篓…" }
        if items.contains(where: \.canMoveToTrash) { return "删除（部分需永久删除）…" }
        return "永久删除…"
    }

    // An inactive pane has no transfer context, but can still branch from its own row.
    private var directoryOpen: DirectoryOpen? {
        guard items.count == 1, isCurrent else { return nil }
        return DirectoryOpen(item: items.first, in: context.browser, layout: owningLayout)
    }

    func allows(_ command: BrowserCommand) -> Bool {
        if case .openDirectory = command { return directoryOpen != nil }
        if result != nil {
            guard case .transfer = command else { return false }
            return isCurrent && command.isAvailable(in: context)
        }
        return isCurrent && command.isAvailable(in: context, items: items)
    }

    func perform(_ command: BrowserCommand, openWith method: BrowserOpen.Method? = nil) {
        if case let .openDirectory(destination) = command {
            directoryOpen?.perform(destination)
            return
        }
        guard allows(command) else { return }
        let browser = context.browser
        // Only a committed item command needs the selection shared by the
        // picker, confirmation sheet and localFiles-side validation.
        if let item = items.first, !browser.selectedIDs.contains(item.id) {
            #if os(macOS)
            if command == .open, browser.selectionMode.separatesFocus {
                browser.focusRow(item.id)
                guard browser.focusedID == item.id else { return }
                BrowserOpen.shared.begin(in: browser, method: method ?? .system, focusedOnly: true)
                return
            }
            #endif
            browser.select([item.id], focus: item.id)
            guard browser.selectedIDs == [item.id] else { return }
        }
        if command == .name(.newFolder), items.isEmpty {
            BrowserNameCommand.newFolder.begin(in: browser, includeSelection: false)
        } else if command == .open {
            #if os(macOS)
            BrowserOpen.shared.begin(in: browser, method: method ?? .system)
            #endif
        } else {
            command.perform(in: context)
        }
    }
}
