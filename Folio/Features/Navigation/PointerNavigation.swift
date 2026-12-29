import Foundation

extension PaneLayout {
    /// Resolve the pointer's pane by identity, including the inactive pane.
    /// A delayed event for a tab which is no longer visible must do nothing.
    @MainActor
    @discardableResult
    func openDirectoryTab(item: BrowserItem?, in browser: BrowserState) -> Bool {
        let context = CommandContext(browser: browser)
        guard context.acceptsCommands, context.hasDirectory,
              let pane = pane(showing: browser),
              let item, item.kind == .directory else { return false }
        let destination: BrowserLocation
        let expected: SavedResource?
        if browser.isLive {
            guard BrowserCommand.open.isAvailable(in: context, items: [item]),
                  let target = item.destination, let resource = item.resource,
                  target.fileLocation?.source == browser.currentLocation?.fileLocation?.source,
                  resource.capabilities.list,
                  let reference = try? SavedResource(resource),
                  browser.visibleItems.contains(where: { $0.id == item.id && $0.resource.map(reference.matches) == true })
            else { return false }
            destination = target
            expected = reference
        } else {
            guard let place = SampleDirectorySource.places.first(where: {
                $0.parent == browser.currentLocation && item.id == "folder-\($0.location.id)"
            }) else { return false }
            destination = place.location
            expected = nil
        }
        activate(pane)
        pane.addTab().browser.openLocationTab(at: destination, from: browser, expecting: expected)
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
