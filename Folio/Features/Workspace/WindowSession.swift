import Foundation
import Observation

@MainActor @Observable
final class WindowSession {
    private(set) var space: SpaceConfiguration
    private(set) var workspace: WorkspaceState
    @ObservationIgnored fileprivate var saved: SavedWindow
    // Switching spaces rebuilds their panes from disk-compatible snapshots.
    // Keep closed tabs only in this window, keyed by space and original pane.
    @ObservationIgnored private var closedTabs: [UUID: [UUID: [TabList.ClosedTab]]] = [:]
    @ObservationIgnored var hasAttachedSheet: () -> Bool = { false }
    fileprivate var canMoveLayout: Bool {
        !hasAttachedSheet() && workspace.layout.panes.allSatisfy { pane in
            pane.tabs.allSatisfy { tab in
                let browser = tab.browser
                return browser.nameEdit == nil && browser.deletion == nil && browser.archivePlan == nil
            }
        }
    }

    let jobs = JobMonitor()
    let bottomPanel: BottomPanel
    private var pending: Set<SavedJob>

    init(space: SpaceConfiguration = SpaceConfiguration(), saved: SavedWindow? = nil) {
        self.space = space
        let initial = saved?.restore(defaultSelection: space.defaultSelection)
            ?? WorkspaceState(spaceID: space.id, defaultSelection: space.defaultSelection)
        workspace = initial
        self.saved = saved ?? SavedWindow(initial, spaceID: space.id)
        bottomPanel = BottomPanel(ratio: saved?.bottomPanelRatio)
        bottomPanel.height = saved?.bottomPanelHeight
        pending = saved?.jobs ?? []
    }

    var snapshot: SavedWindow {
        let active = jobs.jobs.filter(\.isTracking).map { SavedJob($0.summary) }
        var snapshot = saved
        snapshot.bottomPanelHeight = bottomPanel.height
        snapshot.bottomPanelRatio = bottomPanel.divider.ratio
        snapshot.capture(workspace, jobs: pending.union(active))
        return snapshot
    }

    fileprivate func apply(_ snapshot: SavedWindow, space: SpaceConfiguration, reload: Bool) {
        saved = snapshot
        closedTabs = closedTabs.filter { snapshot.contains($0.key) }
        if reload || self.space.id != space.id {
            if snapshot.contains(self.space.id) {
                let panes = workspace.layout.panes.filter(\.canReopenClosedTab)
                closedTabs[self.space.id] = Dictionary(uniqueKeysWithValues: panes.map { ($0.id, $0.closedTabs) })
            }
            workspace = snapshot.restore(defaultSelection: space.defaultSelection,
                                         closedTabs: closedTabs.removeValue(forKey: space.id) ?? [:])
        } else if self.space.defaultSelection != space.defaultSelection {
            workspace.defaultSelection = space.defaultSelection
        }
        if self.space != space { self.space = space }
    }

    func connect(_ localFiles: LocalDirectorySource?) async {
        await jobs.connect(localFiles)
        guard let localFiles else { return }
        let instance = localFiles.context.instanceID
        // ListJobs discovers active jobs. Only look up references that may
        // have finished while the window was closed, using their saved job IDs.
        for job in pending where job.instanceID == instance {
            guard !Task.isCancelled, jobs.source === localFiles else { return }
            if !jobs.jobs.contains(where: { SavedJob($0.summary) == job }) {
                guard let snapshot = try? await localFiles.actions.job(job.reference),
                      !Task.isCancelled, jobs.source === localFiles else { continue }
                jobs.submitted(snapshot)
            }
            pending.remove(job)
        }
    }
}

/// A single document keeps both ends of a cross-window tab move together.
@MainActor @Observable
final class WindowSessionStore {
    static let shared: WindowSessionStore? = {
        #if DEBUG
        if FolioConfiguration.usesSamples && !ProcessInfo.processInfo.arguments.contains("--test-workspaces") { return nil }
        #endif
        return try? WindowSessionStore(url: FolioConfiguration.dataDirectory.appending(path: "windows.json"))
    }()

    private struct Document: Codable {
        var version = 4
        var spaces = [SpaceConfiguration()]
        var showsSingleSpace: Bool?
        var windows: [UUID: SavedWindow] = [:]

        private struct Header: Decodable { let version: Int }

        private struct Legacy: Decodable {
            let spaces: [SpaceConfiguration]
            let showsSingleSpace: Bool?
            let windows: [UUID: SavedWindow.Legacy]
        }

        func validate() throws {
            let ids = Set(spaces.map(\.id))
            let shortcuts = spaces.compactMap(\.effectiveShortcut)
            guard !ids.isEmpty, ids.count == spaces.count,
                  Set(shortcuts).count == shortcuts.count, shortcuts.allSatisfy(SpaceConfiguration.shortcuts.contains),
                  spaces.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  windows.values.allSatisfy({ $0.isValid(in: ids) }) else {
                throw Failure.invalidSpace
            }
        }

        static func load(_ data: Data) throws -> (Document, migrated: Bool) {
            let decoder = JSONDecoder()
            var document: Document
            let version = try decoder.decode(Header.self, from: data).version
            switch version {
            case 4:
                document = try decoder.decode(Document.self, from: data)
            case 3:
                let old = try decoder.decode(Legacy.self, from: data)
                let ids = Set(old.spaces.map(\.id))
                document = Document(spaces: old.spaces, showsSingleSpace: old.showsSingleSpace)
                for (id, window) in old.windows.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                    document.windows[id] = try SavedWindow(migrating: window, spaces: &document.spaces, originalIDs: ids)
                }
            default: throw Failure.unsupportedVersion
            }
            document.spaces = document.spaces.organized()
            try document.validate()
            return (document, version == 3)
        }
    }

    enum Failure: Error { case unsupportedVersion, invalidSpace, lastSpace, closedWindow, busyWindow }

    private let url: URL
    @ObservationIgnored private var windows: [UUID: SavedWindow]
    private var openWindows: [UUID: WindowSession] = [:]
    private var terminating = false
    private(set) var spaces: [SpaceConfiguration]
    // Round-trip the legacy field for v1 space backups only. The title bar always shows the switcher.
    private(set) var showsSingleSpace: Bool

    init(url: URL) throws {
        self.url = url
        let document: Document
        let migrated: Bool
        do {
            (document, migrated) = try Document.load(Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            (document, migrated) = (Document(), false)
        }
        windows = document.windows
        spaces = document.spaces
        showsSingleSpace = document.showsSingleSpace ?? false
        // Publish generated IDs atomically before other stores can reference them.
        if migrated { try write(document) }
    }

    func configurationRestoring(_ imported: [SpaceConfiguration]) -> [SpaceConfiguration] {
        var merged = spaces
        let knownIDs = Set(imported.map(\.id))
        for var space in imported {
            space.shortcut = space.effectiveShortcut
            if let index = merged.firstIndex(where: { $0.id == space.id }) {
                merged[index] = space
            } else if let index = spaces.firstIndex(where: {
                !knownIDs.contains($0.id) && $0.name.localizedCaseInsensitiveCompare(space.name) == .orderedSame
            }) {
                // Keep the destination ID so its window and favorite membership stays valid.
                merged[index].name = space.name
                merged[index].group = space.group
                merged[index].isPinned = space.isPinned
                merged[index].color = space.color
                merged[index].icon = space.icon
                merged[index].shortcut = space.shortcut
                merged[index].favoriteScope = space.favoriteScope
                merged[index].defaultSelection = space.defaultSelection
            } else {
                merged.append(space)
            }
        }
        return merged.organized()
    }

    func restoreConfiguration(spaces imported: [SpaceConfiguration], showsSingleSpace: Bool) throws {
        let merged = configurationRestoring(imported)
        try commit {
            $0.spaces = merged
            $0.showsSingleSpace = showsSingleSpace
        }
    }

    func addSpace(_ space: SpaceConfiguration, activatingIn session: WindowSession? = nil) throws {
        guard !spaces.contains(where: { $0.id == space.id }) else { throw Failure.invalidSpace }
        let windowID = try session.map(windowID(for:))
        try commit { next in
            next.spaces.insertGrouped(space)
            if let windowID { next.windows[windowID]?.activate(space.id) }
        }
    }

    func updateSpace(_ space: SpaceConfiguration) throws {
        guard let index = spaces.firstIndex(where: { $0.id == space.id }) else { throw Failure.invalidSpace }
        let previous = spaces[index]
        let joinsGroup = space.group != nil && spaces.contains { $0.group == space.group }
        try commit { next in
            if previous.isPinned != space.isPinned ||
                (previous.group != space.group && (previous.group != nil || joinsGroup)) {
                next.spaces.remove(at: index)
                next.spaces.insertGrouped(space)
            } else {
                next.spaces[index] = space
            }
        }
    }

    private func windowID(for session: WindowSession) throws -> UUID {
        guard let windowID = openWindows.first(where: { $0.value === session })?.key else {
            throw Failure.closedWindow
        }
        return windowID
    }

    func activate(_ id: UUID, in session: WindowSession) throws {
        let windowID = try windowID(for: session)
        guard spaces.contains(where: { $0.id == id }) else { throw Failure.invalidSpace }
        guard session.space.id != id else { return }
        try commit { $0.windows[windowID]?.activate(id) }
    }

    struct Destination: Identifiable {
        let id: UUID
        let title: String
        let layoutID: UUID
        let exchanges: Bool
    }

    func destinations(for session: WindowSession) -> [Destination] {
        let targets = openWindows.filter { $0.value !== session }.sorted { $0.key.uuidString < $1.key.uuidString }
        return targets.enumerated().map { index, pair in
            let window = pair.value
            let folder = window.workspace.browser.tabTitle ?? "Folio"
            let title = "\(index + 1) · \(window.space.name) · \(folder)"
            return Destination(id: pair.key, title: title, layoutID: window.workspace.id,
                               exchanges: window.saved.contains(session.space.id))
        }
    }

    func moveLayout(_ layoutID: UUID, from session: WindowSession, to target: Destination) throws {
        let source = try windowID(for: session)
        guard source != target.id, session.workspace.id == layoutID,
              let other = openWindows[target.id], other.workspace.id == target.layoutID else {
            throw Failure.closedWindow
        }
        guard session.canMoveLayout, other.canMoveLayout else { throw Failure.busyWindow }
        try commit(reloading: [source, target.id]) { document in
            guard var origin = document.windows[source], var destination = document.windows[target.id] else {
                throw Failure.closedWindow
            }
            origin.moveLayout(to: &destination)
            document.windows[source] = origin
            document.windows[target.id] = destination
        }
    }

    func moveSpace(_ space: SpaceConfiguration, by step: Int) throws {
        guard let index = spaces.firstIndex(of: space), [-1, 1].contains(step),
              spaces.indices.contains(index + step), spaces[index + step].isPinned == space.isPinned
        else { throw Failure.invalidSpace }
        try commit { $0.spaces.moveGrouped(from: index, onto: index + step) }
    }

    func removeSpace(_ id: UUID) throws {
        guard spaces.contains(where: { $0.id == id && !$0.isPinned }) else { throw Failure.invalidSpace }
        guard let fallback = spaces.first(where: { $0.id != id }) else { throw Failure.lastSpace }
        try commit { next in
            next.spaces.removeAll { $0.id == id }
            for key in next.windows.keys { next.windows[key]?.remove(id, fallback: fallback.id) }
        }
    }

    /// Persist changes to configuration and all affected windows together.
    /// If writing fails, keep every live window on its original workspace.
    private func commit(reloading: Set<UUID> = [], _ change: (inout Document) throws -> Void) throws {
        var next = snapshot
        try change(&next)
        try next.validate()
        try write(next)
        windows = next.windows
        if spaces != next.spaces { spaces = next.spaces }
        showsSingleSpace = next.showsSingleSpace ?? false
        for (id, session) in openWindows {
            guard let saved = windows[id],
                  let space = spaces.first(where: { $0.id == saved.activeSpaceID }) else { continue }
            session.apply(saved, space: space, reload: reloading.contains(id))
        }
    }

    func open(_ id: UUID, multiple: Bool, reopen: (UUID) -> Void) -> WindowSession {
        if let existing = openWindows[id] { return existing }
        let first = openWindows.isEmpty
        // macOS can restore scene IDs, or create a fresh default scene.
        if first, windows[id] == nil, let previous = windows.keys.first {
            windows[id] = windows.removeValue(forKey: previous)
        }
        let space = spaces.first { $0.id == windows[id]?.activeSpaceID } ?? spaces[0]
        let session = WindowSession(space: space, saved: windows[id])
        openWindows[id] = session
        observe(session, id: id)
        if first {
            if multiple {
                for other in windows.keys where other != id { reopen(other) }
            } else {
                windows = windows.filter { $0.key == id }
            }
        }
        return session
    }

    private func observe(_ session: WindowSession, id: UUID) {
        _ = withObservationTracking {
            session.snapshot
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !self.terminating, let session, self.openWindows[id] === session else { return }
                self.observe(session, id: id)
                self.save()
            }
        }
    }

    func close(_ id: UUID) {
        guard !terminating, let session = openWindows.removeValue(forKey: id) else { return }
        session.bottomPanel.closeAll()
        windows[id] = openWindows.isEmpty ? session.snapshot : nil
        save()
    }

    func terminate() {
        terminating = true
        save()
    }

    private var snapshot: Document {
        var next = Document(spaces: spaces, showsSingleSpace: showsSingleSpace, windows: windows)
        for (id, session) in openWindows { next.windows[id] = session.snapshot }
        return next
    }

    private func save() {
        do {
            try write(snapshot)
        } catch {
            NSLog("无法保存窗口现场：%@", error.localizedDescription)
        }
    }

    private func write(_ document: Document) throws {
        let data = try JSONEncoder().encode(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }
}

private extension Array where Element == SpaceConfiguration {
    /// Snapshots and backups may combine groups from multiple windows.
    func organized() -> Self {
        var result = Self()
        var groups: [TabGroup] = []
        for var space in self {
            if let group = space.group {
                let imported = group.imported(into: groups)
                if !groups.contains(imported) { groups.append(imported) }
                space.group = imported
            }
            result.insertGrouped(space)
        }
        return result
    }
}
