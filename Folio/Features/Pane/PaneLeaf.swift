import Foundation
import Observation

/// Only browser leaves own location tabs or participate in file transfers.
enum PaneLeaf: Identifiable {
    case browser(PaneState)
    case tool(ToolPane)

    var id: UUID {
        switch self {
        case .browser(let pane): pane.id
        case .tool(let tool): tool.id
        }
    }

    var floatingTool: ToolPane? {
        if case let .tool(tool) = self, tool.isFloating { tool } else { nil }
    }

    var browserPane: PaneState? {
        if case let .browser(pane) = self { pane } else { nil }
    }
}

@Observable
final class ToolPane: Identifiable {
    enum Follow: Codable, Hashable {
        case automatic
        case bound(PaneState.ID)
        case group(PaneLinkGroup.ID)
        case independent

        func source(in layout: PaneLayout) -> PaneState? {
            switch self {
            case .automatic: layout.activePane
            case .group(let id): layout.groupSource(id)
            case .bound(let id): layout.panes.first { $0.id == id }
            case .independent: nil
            }
        }
    }

    /// Only independent panes keep captured content. Linked panes read the
    /// current location tab on demand, even after a swap or a tab change.
    enum Content: Codable, Equatable {
        case inspector(InspectorDetails?)
        case preview(PanePreview?)
        case jobs(Set<SavedJob>?)
        case shelf

        var empty: Self {
            switch self {
            case .inspector: .inspector(nil)
            case .preview: .preview(nil)
            case .jobs: .jobs(nil)
            case .shelf: .shelf
            }
        }
    }

    let id: UUID
    private(set) var content: Content
    private(set) var follow: Follow
    var isFloating = false
    var floatingFrame: CGRect?

    init(id: UUID = UUID(), content: Content, follow: Follow = .automatic) {
        self.id = id
        self.content = follow == .independent ? content : content.empty
        self.follow = follow
    }

    /// Follow only an acknowledged edit of the exact pinned entry. A normal
    /// directory event replacing the same path never authorizes this change.
    func refreshPreview(after edit: FolioJobItemResult) {
        guard follow == .independent, case .preview(.local(let previous)) = content,
              edit.state == .completed, previous.reference == edit.source,
              edit.source.id.source == edit.output.id.source, edit.source.address == edit.output.address,
              let current = try? SavedResource(edit.output) else { return }
        content = .preview(.local(current))
    }

    func source(in layout: PaneLayout) -> PaneState? {
        follow.source(in: layout)
    }

    /// nil means the binding broke. An empty selection is still a valid source.
    @MainActor
    func displayed(in layout: PaneLayout, jobs: [FolioJobSnapshot]) -> Content? {
        if follow == .independent { return content }
        guard let browser = source(in: layout)?.browser else { return nil }
        switch content {
        case .inspector: return .inspector(InspectorDetails(browser: browser))
        case .preview: return .preview(PanePreview(selectionIn: browser))
        case .shelf: return .shelf
        case .jobs:
            return .jobs(Self.references(in: jobs, matching: browser.selectedItems))
        }
    }

    // Keep identities only. The window's monitor remains authoritative for
    // progress, conflict choices and which controls are currently available.
    static func references(in jobs: [FolioJobSnapshot], matching selection: [BrowserItem]) -> Set<SavedJob> {
        let ids = Set(selection.compactMap { $0.resource?.id })
        let shown = jobs.filter { job in
            selection.isEmpty || job.items.contains { item in
                item.hasSource && ids.contains(item.source.id)
                    || item.hasOutput && ids.contains(item.output.id)
                    || item.hasConflict && ids.contains(item.conflict.existing.id)
            }
        }
        return Set(shown.map { SavedJob($0.summary) })
    }

    @MainActor
    func setFollow(_ mode: Follow, in layout: PaneLayout, jobs: [FolioJobSnapshot]) {
        guard mode != follow else { return }
        if mode == .independent {
            guard let snapshot = displayed(in: layout, jobs: jobs) else { return }
            content = snapshot
        } else {
            content = content.empty
        }
        follow = mode
    }
}

/// A preview holds the selected identity, never a mutable browser selection
/// or a URL that could point at another file after the scene is restored.
enum PanePreview: Codable, Equatable {
    case sample(BrowserLocation, BrowserItem.ID)
    case local(SavedResource)

    @MainActor
    init?(selectionIn browser: BrowserState) {
        guard let location = browser.currentLocation,
              let item = browser.focusedItem else { return nil }
        if browser.isLive {
            guard BrowserOpen.isAvailable(in: browser, items: [item]),
                  let source = location.fileLocation?.source,
                  (try? item.localURL(from: source)) != nil,
                  let resource = item.resource, let reference = try? SavedResource(resource) else { return nil }
            self = .local(reference)
        } else {
            self = .sample(location, item.id)
        }
    }
}
