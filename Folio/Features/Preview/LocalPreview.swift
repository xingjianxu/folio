import Foundation

@MainActor
extension BrowserState {
    // The list owns the actual panel and its selection restoration. Buttons
    // preview the inspected item even when checkbox focus is on another row.
    var quickLookTarget: BrowserItem.ID? {
        guard archive == nil else { return nil }
        switch presentedKind {
        case .list, .grid, .gallery, .compact, .columns, .masonry: break
        default: return nil
        }
        guard let item = selectedCount == 1 ? selectedItems.first : focusedItem else { return nil }
        if isLive, LocalPreview.url(for: item, in: self) == nil { return nil }
        return item.id
    }

    var canQuickLook: Bool { quickLookTarget != nil }

    func requestQuickLook() {
        quickLookRequest = quickLookTarget
    }
}

/// Preview navigation temporarily follows the list. Restore by resource identity
/// so that a replacement file at the same path never inherits the selection.
@MainActor
struct LocalPreview {
    private weak var owner: BrowserState?
    private let location: BrowserLocation
    let restore: () -> Void

    init?(browser: BrowserState, focus: BrowserItem.ID? = nil) {
        guard let location = browser.currentLocation else { return nil }
        owner = browser
        self.location = location
        restore = browser.selectionRestorer()
        if let focus { browser.focusRow(focus) }
        guard url(in: browser) != nil else {
            if focus != nil { restore() }
            return nil
        }
    }

    func url(in browser: BrowserState) -> URL? {
        guard browser === owner, browser.currentLocation == location, let item = browser.focusedItem else { return nil }
        // Spotlight can still report a path after the file has been replaced.
        if let file = item.recentFile {
            guard let original = item.resource,
                  let current = try? LocalFiles.resource(at: file.url, source: original.id.source, rememberLocation: false),
                  original.id == current.id, original.address == current.address,
                  current.capabilities.read else { return nil }
        }
        return Self.url(for: item, in: browser)
    }

    fileprivate static func url(for item: BrowserItem, in browser: BrowserState) -> URL? {
        guard BrowserOpen.isAvailable(in: browser, items: [item]),
              let source = browser.currentLocation?.fileLocation?.source else { return nil }
        return try? item.localURL(from: source)
    }

    func move(by step: Int, in browser: BrowserState) {
        guard browser === owner, browser.currentLocation == location, let row = browser.focusedRow,
              let next = browser.item(at: row + step) else { return }
        browser.focusRow(next.id)
        browser.revealID = next.id
    }
}
