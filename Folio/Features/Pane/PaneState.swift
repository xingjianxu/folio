import Foundation
import Observation

@Observable
final class LocationTab: Identifiable {
    let id = UUID()
    var isPinned = false
    var group: TabGroup?
    fileprivate(set) var permanentBrowser: BrowserState

    init() { permanentBrowser = BrowserState() }
    init(browser: BrowserState) { permanentBrowser = browser }

    private(set) var peek: BrowserState?
    var browser: BrowserState { peek ?? permanentBrowser }

    func beginPeek() {
        guard peek == nil, let target = Peek(permanentBrowser) else { return }
        peek = target.open(in: permanentBrowser)
    }

    var canPromotePeek: Bool {
        guard let peek else { return false }
        return peek.directory != nil && peek.failedLocation == nil && peek.requestID == nil
            && peek.archive == nil && !peek.isOpening
    }

    func closePeek() {
        guard let peek else { return }
        self.peek = nil
        permanentBrowser.selectionMode = peek.selectionMode
        permanentBrowser.listFocusRequest = UUID()
        if permanentBrowser.scrollAnchor == nil || !permanentBrowser.filterQuery.isEmpty {
            permanentBrowser.revealID = permanentBrowser.focusedID
        }
    }

    var selectedIDs: Set<BrowserItem.ID> {
        get { browser.selectedIDs }
        set { browser.select(newValue) }
    }
    var scrollAnchor: BrowserItem.ID? {
        get { browser.scrollAnchor }
        set { browser.scrollAnchor = newValue }
    }
}

@Observable
final class PaneState: TabList, Identifiable {
    let id: UUID
    let link = PaneLink()
    var browser: BrowserState { selectedTab.browser }

    // The pane chooses one interaction mode. Each tab keeps its
    // own selection and adopts the receiving pane's mode when transferred.
    var selectionMode: BrowserSelectionMode {
        get { selectionOverride ?? spaceSelectionMode }
        set { selectionOverride = newValue }
    }

    var selectionOverride: BrowserSelectionMode? {
        didSet { applySelectionMode() }
    }
    var spaceSelectionMode = BrowserSelectionMode.standard {
        didSet { applySelectionMode() }
    }

    private func applySelectionMode() {
        for tab in tabs where tab.browser.selectionMode != selectionMode {
            tab.browser.selectionMode = selectionMode
        }
    }

    override func makeTab() -> LocationTab {
        let parent = selectedTab.permanentBrowser
        let tab = parent.isLive ? LocationTab(browser: BrowserState(locationTabOf: parent)) : LocationTab()
        tab.browser.selectionMode = selectionMode
        return tab
    }

    @MainActor
    func openExternalDirectory(_ url: URL) {
        let parent = selectedTab.permanentBrowser
        guard parent.isLive else { return }
        let root = parent.initialLocation ?? BrowserLocation(parent.localFiles?.context.initialLocation
                                                             ?? FolioContext.shared.initialLocation)
        guard let location = root.replacingPath(LocalFiles.path(of: url)) else { return }
        if selectedTab.peek == nil, parent.archive == nil, parent.failedLocation == nil,
           parent.requestedLocation == location { return }

        // Use the untouched initial tab only. Restoring and not-yet-visible tabs
        // already have a requested location, even before their first listing.
        let fresh = tabs.count == 1 && parent.requestedLocation == nil && parent.errorMessage == nil
        let target = fresh ? parent : addTab().browser
        target.startTab(at: location)
    }

    @discardableResult
    override func transferTab(_ id: UUID, to destination: TabList, before targetID: UUID?) -> Bool {
        let mode = destination.selectedTab.browser.selectionMode
        guard super.transferTab(id, to: destination, before: targetID) else { return false }
        destination.selectedTab.browser.selectionMode = mode
        return true
    }

    init(docking tab: LocationTab, mode: BrowserSelectionMode?, defaultMode: BrowserSelectionMode) {
        id = UUID()
        selectionOverride = mode
        spaceSelectionMode = defaultMode
        super.init(initial: tab)
        applySelectionMode()
    }

    init(id: UUID = UUID(), browser: BrowserState? = nil) {
        self.id = id
        super.init(initial: LocationTab(browser: browser ?? BrowserState()))
        if let browser, browser.selectionMode != .standard { selectionOverride = browser.selectionMode }
    }
}

extension PaneLayout {
    enum PeekDestination { case pane, tab }

    func promotePeek(in source: PaneState, to destination: PeekDestination) {
        let tab = source.selectedTab
        guard panes.contains(where: { $0 === source }), tab.canPromotePeek,
              let browser = tab.peek else { return }
        let target: LocationTab
        switch destination {
        case .tab:
            activate(source)
            target = source.addTab()
        case .pane:
            guard let added = split(source, along: .horizontal) else { return }
            added.selectionOverride = source.selectionOverride
            target = added.selectedTab
        }
        // Adopt the live browser, including its selection, history and cursor.
        tab.closePeek()
        target.permanentBrowser = browser
        browser.listFocusRequest = UUID()
    }
}
