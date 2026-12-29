import Foundation

/// A directory can come from a pointer hit in any visible pane, or from
/// the active pane's keyboard target. Resolve both against the live listing.
@MainActor
struct DirectoryOpen {
    enum Destination { case tab, pane }

    private let layout: PaneLayout
    private let pane: PaneState
    private let browser: BrowserState
    private let destination: BrowserLocation
    private let expected: SavedResource?

    static func keyboardItem(in browser: BrowserState) -> BrowserItem? {
        if browser.selectionMode.separatesFocus { return browser.focusedItem }
        guard browser.resultSelection == nil, browser.selectedIDs.count == 1 else { return nil }
        return browser.selectedItems.first
    }

    init?(in browser: BrowserState, layout: PaneLayout?, items: [BrowserItem]? = nil) {
        let context = CommandContext(browser: browser)
        guard context.acceptsCommands, context.hasDirectory, browser.selectionIsCurrent,
              let layout, let pane = layout.pane(showing: browser) else { return nil }
        // A keyboard selection survives page eviction within the same result.
        // Explicit pointer targets must still belong to a loaded row.
        let item: BrowserItem
        if let items {
            guard items.count == 1, let hit = items.first, hit.kind == .directory,
                  let current = browser.visibleItems.first(where: { $0.id == hit.id }),
                  current.resource == hit.resource else { return nil }
            item = current
        } else {
            guard let selected = Self.keyboardItem(in: browser) else { return nil }
            item = selected
        }
        guard item.kind == .directory else { return nil }
        self.layout = layout
        self.pane = pane
        self.browser = browser
        if browser.isLive {
            guard BrowserCommand.open.isAvailable(in: context, items: [item]),
                  let target = item.destination, let resource = item.resource,
                  target.fileLocation?.source == browser.currentLocation?.fileLocation?.source,
                  resource.capabilities.list,
                  let reference = try? SavedResource(resource) else { return nil }
            destination = target
            expected = reference
        } else {
            guard let place = SampleDirectorySource.places.first(where: {
                $0.parent == browser.currentLocation && item.id == "folder-\($0.location.id)"
            }) else { return nil }
            destination = place.location
            expected = nil
        }
    }

    func perform(_ target: Destination) {
        let child: BrowserState
        switch target {
        case .tab:
            layout.activate(pane)
            child = pane.addTab().browser
        case .pane:
            guard let added = layout.split(pane, along: .horizontal, tab: pane.makeTab()) else { return }
            child = added.browser
        }
        child.openLocationTab(at: destination, from: browser, expecting: expected)
    }
}

extension PaneLayout {
    @MainActor
    @discardableResult
    func openDirectoryTab(item: BrowserItem?, in browser: BrowserState) -> Bool {
        guard let item, let action = DirectoryOpen(in: browser, layout: self, items: [item]) else { return false }
        action.perform(.tab)
        return true
    }
}

extension TabList {
    func stepTab(by step: Int) {
        guard let current = tabs.firstIndex(where: { $0 === selectedTab }),
              tabs.indices.contains(current + step) else { return }
        selectTab(tabs[current + step].id)
    }
}

extension FolioRowMetrics {
    func zoom(by steps: Int) -> FolioRowMetrics {
        let height = min(96, max(20, rowHeight + 4 * CGFloat(steps)))
        return FolioRowMetrics(rowHeight: height, spacing: spacing, listFontSize: listFontSize)
    }
}
