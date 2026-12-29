import Foundation
import Observation

/// One pointer drag can visit several native views. Keep its temporary
/// presentation separate from the tabs saved by the window session.
@MainActor @Observable
final class SpringNavigation {
    static let shared = SpringNavigation()

    private weak var pane: PaneState?
    private var tab: LocationTab?
    private var preview: BrowserState?
    private var previewReference: SavedResource?
    private var pathUnderPointer: BrowserState?

    private var expanded: [DirectoryTree.Node] = []
    private var sequence: Int?
    private var sources: TransferSources.Resolved?
    private var destination: ObjectIdentifier?
    private var departure: Task<Void, Never>?
    private var submitting = false

    private var label: String?
    private weak var sidebarBrowser: BrowserState?
    private var scrollRestorers: [ObjectIdentifier: () -> Void] = [:]

    func rememberScroll(_ id: ObjectIdentifier, restore: @escaping () -> Void) {
        if scrollRestorers[id] == nil { scrollRestorers[id] = restore }
    }

    func describe(_ label: String, from view: ObjectIdentifier, for browser: BrowserState?) {
        guard destination == view else { return }
        self.label = label
        sidebarBrowser = pane == nil ? browser : nil
    }

    func description(in pane: PaneState) -> String? {
        self.pane === pane || sidebarBrowser === pane.browser ? label : nil
    }

    // Keep ancestors under the pointer while their contents are previewed.
    // Shortening the path would slide another destination under the cursor.
    func path(in pane: PaneState) -> BrowserState {
        if self.pane === pane, let pathUnderPointer { return pathUnderPointer }
        return browser(in: pane)
    }

    func displayedTab(in pane: PaneState) -> LocationTab {
        if self.pane === pane, let tab, pane.tabs.contains(where: { $0 === tab }) { return tab }
        return pane.selectedTab
    }

    func browser(in pane: PaneState) -> BrowserState {
        let shown = displayedTab(in: pane)
        if shown === tab, let preview { return preview }
        return shown.browser
    }

    func enter(_ sequence: Int, view: ObjectIdentifier, in pane: PaneState?) {
        if self.sequence != sequence { reset() }
        else if self.pane !== pane { restorePosition() }
        departure?.cancel()
        departure = nil
        self.sequence = sequence
        if destination != view { pathUnderPointer = nil }
        destination = view
        self.pane = pane
    }

    // Resolve Finder URLs once per drag. Changing the visible destination must
    // never rebind a path to a replacement file halfway through the gesture.
    func resolve(_ files: TransferSources, in source: FolioSourceKey, page: TransferSources.Page) async throws
        -> TransferSources.Resolved {
        if let sources {
            guard sources.selections.allSatisfy({ $0.origin.id.source == source })
                else { throw DirectoryFailure(.unsupported) }
            return sources
        }
        let batch = try await files.resolve(in: source, page: page)
        try Task.checkCancellation()
        sources = batch
        return batch
    }

    func leave(_ view: ObjectIdentifier) {
        guard destination == view, !submitting else { return }
        destination = nil
        label = nil
        // Allow a short crossing over gaps between the strip, path and table.
        departure = Task {
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            reset()
        }
    }

    func end(_ sequence: Int) {
        if self.sequence == sequence, !submitting { reset() }
    }

    func switchTab(_ tab: LocationTab, from view: ObjectIdentifier) {
        guard destination == view, let pane, pane.tabs.contains(where: { $0 === tab }) else { return }
        self.tab = tab
        preview = nil
        previewReference = nil
    }

    func open(_ folder: FolioResource, from view: ObjectIdentifier, using client: any DirectoryClient,
              keepPath: Bool = false) async {
        guard let pane, destination == view, let reference = try? SavedResource(folder) else { return }
        let parent = browser(in: pane)
        guard parent.currentLocation != folder.transferLocation else { return }
        let candidate = BrowserState(client: client)
        candidate.openLocationTab(at: folder.transferLocation, from: parent, expecting: reference)
        await candidate.loadPending()
        guard !Task.isCancelled, destination == view, self.pane === pane, browser(in: pane) === parent,
              candidate.currentLocation == folder.transferLocation,
              candidate.failedLocation == nil else { return }
        tab = displayedTab(in: pane)
        pathUnderPointer = keepPath ? parent : nil
        preview = candidate
        previewReference = reference
    }

    func expand(_ node: DirectoryTree.Node, from view: ObjectIdentifier, using client: (any DirectoryClient)?) async {
        guard destination == view, !node.isExpanded else { return }
        expanded.append(node)
        await node.expand(using: client)
    }

    /// AppKit ends a drag before the optional action menu and identity checks finish.
    func beginSubmission(from view: ObjectIdentifier) -> Bool {
        guard destination == view, !submitting else { return false }
        submitting = true
        return true
    }

    func finish(_ sequence: Int, accepted: Bool) {
        guard self.sequence == sequence, submitting else { return }
        if accepted { scrollRestorers.removeAll() }
        if accepted, let pane, let tab, pane.tabs.contains(where: { $0 === tab }) {
            pane.selectTab(tab.id)
            if let location = preview?.currentLocation, let resource = preview?.directory?.resource,
               let previewReference, previewReference.matches(resource) {
                tab.browser.navigate(to: location, expecting: previewReference)
            }
        }
        reset()
    }

    /// A wide row can take longer to cross than the spring delay. Start
    /// counting only once the pointer settles on the same destination.
    struct Hover {
        private var start: TimeInterval?
        private var anchor = CGPoint.zero

        mutating func ready(at point: CGPoint, changed: Bool, now: TimeInterval) -> Bool {
            if changed || start == nil || hypot(point.x - anchor.x, point.y - anchor.y) > 4 {
                start = now
                anchor = point
                return false
            }
            return now - (start ?? now) >= 0.95
        }
    }

    static func scrollStep(at offset: CGFloat, length: CGFloat) -> CGFloat? {
        let edge = min(20, length / 4)
        guard offset >= 0, offset <= length, edge > 0 else { return nil }
        if offset < edge { return offset - edge }
        if offset > length - edge { return offset - length + edge }
        return nil
    }

    private func restorePosition() {
        for restore in scrollRestorers.values { restore() }
        scrollRestorers.removeAll()
        label = nil
        sidebarBrowser = nil
        for node in expanded.reversed() { node.collapse() }
        expanded.removeAll()
        tab = nil
        pathUnderPointer = nil
        preview = nil
        previewReference = nil
        pane = nil
    }

    private func reset() {
        restorePosition()
        departure?.cancel()
        departure = nil
        sources = nil
        sequence = nil
        destination = nil
        submitting = false
    }
}
