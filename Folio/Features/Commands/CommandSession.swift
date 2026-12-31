import AppKit
import Observation

@MainActor @Observable
final class CommandSession {
    enum Action { case enter, newTab, otherPane, copy, copyPath, preview }
    let context: CommandContext
    private let perform: (BrowserCommand) -> Void
    private let finish: ((() -> Void)?) -> Void
    private let spaceID: UUID?
    private let origin: BrowserLocation?
    private let folderID: FolioResourceID?
    private let targetLocation: BrowserLocation?
    private let targetID: FolioResourceID?
    private(set) var text = ""
    private(set) var query = CommandQuery("")
    private(set) var results: [CommandHit] = []
    private(set) var selection: CommandHit.Target?
    private(set) var choosing = false
    private(set) var previewing = false
    private(set) var previewURL: URL?
    private(set) var notice: String?
    private(set) var searching = false
    var confirmingClear = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?

    init(context: CommandContext, finish: @escaping ((() -> Void)?) -> Void) {
        self.context = context
        self.finish = finish
        perform = context.commandCenterHandler()
        spaceID = context.window?.session.space.id
        origin = context.browser.currentLocation
        folderID = context.browser.directory?.resource?.id
        targetLocation = context.target?.currentLocation
        targetID = context.target?.directory?.resource?.id
        update("")
    }

    var selected: CommandHit? { results.first { $0.id == selection } }

    func cancel() {
        actionTask?.cancel()
        searchTask?.cancel()
        searching = false
    }

    private func resetAction() {
        actionTask?.cancel()
        notice = nil
        previewURL = nil
        previewing = false
        confirmingClear = false
    }

    func update(_ text: String) {
        resetAction()
        searchTask?.cancel()
        self.text = text
        query = CommandQuery(text, tags: context.tags != nil)
        results = CommandHit.results(for: query, in: context)
        selection = results.first?.id
        choosing = false
        searching = false
        let browser = context.browser
        guard query.searchesIndex, let files = browser.localFiles else { return }
        searching = true
        searchTask = Task { [weak self, query] in
            do {
                try await Task.sleep(for: .milliseconds(150))
                let matches = try await files.context.information.commandMatches(
                    query, visibility: browser.visibility, showHidden: browser.showsHiddenItems)
                guard let self, !Task.isCancelled, self.query == query else { return }
                searching = false
                guard !matches.isEmpty else { return }
                let next = CommandHit.results(for: query, in: context, indexed: matches)
                // A late batch must never move an arrow-key selection or replace
                // an item under preview with another of the same name.
                if choosing, !next.contains(where: { $0.id == selection }) { return }
                results = next
                if !choosing { selection = next.first?.id }
            } catch {
                if !Task.isCancelled { self?.searching = false; self?.notice = "索引暂不可用" }
            }
        }
    }

    func step(_ delta: Int) {
        guard !confirmingClear, let index = results.firstIndex(where: { $0.id == selection }) else { return }
        choosing = true
        var next = index + delta
        while results.indices.contains(next) {
            let row = results[next]
            if !previewing || row.canPreview {
                let preview = previewing
                resetAction()
                selection = row.id
                if preview { run(.preview) }
                return
            }
            next += delta
        }
    }

    func escape() {
        if previewing || confirmingClear { resetAction() }
        else { finish(nil) }
    }

    func togglePreview() -> Bool {
        if previewing { resetAction(); return true }
        guard choosing, selected?.canPreview == true, !confirmingClear else { return false }
        run(.preview)
        return true
    }

    var hasHistory: Bool {
        guard let spaceID, let files = context.browser.localFiles else { return false }
        return !files.context.directoryHistory.visits(in: spaceID).isEmpty
    }

    func clearHistory() {
        guard let spaceID, current, let files = context.browser.localFiles else { return }
        do {
            try files.context.directoryHistory.clear(spaceID)
            update(text)
        } catch { confirmingClear = false; notice = "无法清空访问记录" }
    }

    private var current: Bool {
        context.acceptsCommands && context.presentation?.showsCenter == true &&
            context.window?.session.space.id == spaceID &&
            context.browser.currentLocation == origin && context.browser.directory?.resource?.id == folderID
    }

    private func validate(_ hit: CommandHit) throws {
        guard current else { throw DirectoryFailure(.stale) }
        switch hit.id {
        case .tab(let paneID, let tabID):
            guard let pane = context.layout?.panes.first(where: { $0.id == paneID }),
                  let tab = pane.tabs.first(where: { $0.id == tabID }),
                  hit.reference == nil || tab.browser.savedBrowser?.reference == hit.reference else {
                throw DirectoryFailure(.stale)
            }
        case .favorite:
            guard let window = context.window, let entry = hit.favorite,
                  window.favoriteStore?.contains(entry, in: window.session.space) == true else {
                throw DirectoryFailure(.stale)
            }
        case .command(.select(let id)):
            guard let row = context.browser.visibleItems.first(where: { $0.id == id }),
                  row.resource?.address == hit.item?.resource?.address,
                  row.resource?.id == hit.item?.resource?.id else { throw DirectoryFailure(.stale) }
        case .resource where hit.section == .recent:
            guard let spaceID, let files = context.browser.localFiles,
                  files.context.directoryHistory.visits(in: spaceID).contains(where: { $0.directory == hit.reference })
            else { throw DirectoryFailure(.stale) }
        default: break
        }
    }

    func run(_ action: Action, clicked: CommandHit? = nil) {
        guard !confirmingClear, let hit = clicked ?? selected else { return }
        if action != .enter && hit.reference == nil { return }
        resetAction()
        selection = hit.id
        if action == .enter, case .command(let command) = hit.id, hit.item == nil {
            finish { [perform] in perform(command) }
            return
        }
        if action == .preview { previewing = true }
        actionTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try validate(hit)
                var resource: FolioResource?
                if let saved = hit.reference {
                    guard let files = context.browser.localFiles else { throw DirectoryFailure(.stale) }
                    let url = try LocalFiles.url(saved.reference.address)
                    let mount = try NetworkVolumes.check(url)
                    let result = try await files.context.information.resource(saved.reference)
                    guard try NetworkVolumes.check(url) == mount else { throw MountFailure.offline }
                    try Task.checkCancellation()
                    try validate(hit)
                    guard saved.matches(result), result.capabilities.read,
                          !hit.isFolder || result.capabilities.list else { throw DirectoryFailure(.accessDenied) }
                    resource = result
                }
                switch action {
                case .enter, .newTab, .otherPane:
                    try navigate(hit, resource: resource, action: action)
                case .preview, .copy, .copyPath:
                    guard let resource else { throw DirectoryFailure(.stale) }
                    let item = LocalDirectorySource.item(.with { $0.resource = resource })
                    if action == .preview {
                        previewURL = try item.localURL(from: resource.id.source)
                    } else {
                        try Self.copy(item, pathOnly: action == .copyPath, to: .general)
                        notice = action == .copyPath ? "已复制路径" : "已复制项目"
                        try await Task.sleep(for: .seconds(2))
                        notice = nil
                    }
                }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    static func copy(_ item: BrowserItem, pathOnly: Bool, to board: NSPasteboard) throws {
        guard let resource = item.resource else { throw DirectoryFailure(.stale) }
        if pathOnly {
            guard let path = String(data: resource.address.local.path, encoding: .utf8) else {
                throw DirectoryFailure(.unsupported)
            }
            board.clearContents()
            guard board.setString(path, forType: .string) else { throw DirectoryFailure(.io) }
        } else {
            try FileClipboard.write([item], from: resource.id.source, to: board)
        }
    }

    private func navigate(_ hit: CommandHit, resource: FolioResource?, action: Action) throws {
        guard let layout = context.layout else { throw DirectoryFailure(.stale) }
        let source = layout.activePane
        if action == .enter {
            switch hit.id {
            case .tab(let paneID, let tabID):
                guard let pane = layout.panes.first(where: { $0.id == paneID }) else { throw DirectoryFailure(.stale) }
                finish {
                    layout.activate(pane)
                    pane.selectTab(tabID)
                    pane.browser.listFocusRequest = UUID()
                }
                return
            case .favorite(let id):
                finish { [context] in BrowserCommand.window(.favorite, id.uuidString).perform(in: context) }
                return
            case .command(let command) where !hit.isFolder:
                finish { [perform, context] in
                    perform(command)
                    if let id = hit.item?.id, context.browser.selectedIDs == [id] { context.browser.revealID = id }
                }
                return
            default: break
            }
        }
        let other = action == .otherPane
        if other {
            if let message = layout.lockedTargetProblem { throw DirectoryFailure(message) }
            guard context.target?.currentLocation == targetLocation, context.target?.directory?.resource?.id == targetID,
                  layout.targetPane != nil || layout.panes.count == 1 else { throw DirectoryFailure(.stale) }
        }
        let newTab = action != .enter
        guard let saved = hit.reference, let resource else {
            if !source.browser.isLive, let item = hit.item, let place = SampleDirectorySource.places.first(where: {
                $0.parent == source.browser.currentLocation && item.id == "folder-\($0.location.id)"
            }) { finish { source.browser.navigate(to: place.location) }; return }
            throw DirectoryFailure(.stale)
        }
        let sourceBrowser = context.browser
        finish {
            let browser: BrowserState
            if newTab {
                if other && layout.targetPane == nil {
                    guard let added = layout.split(source, along: .horizontal, tab: source.makeTab()) else { return }
                    browser = added.browser
                } else {
                    let pane = other ? layout.targetPane : source
                    guard let pane else { return }
                    layout.activate(pane)
                    browser = pane.addTab().browser
                }
            } else { browser = source.browser }
            if let entry = hit.favorite, case .directoryView = entry.target,
               let window = self.context.window, let store = window.favoriteStore,
               let presentation = self.context.presentation {
                window.favorites.open(entry, in: browser, space: window.session.space,
                                      store: store, commands: presentation)
            } else if hit.isFolder {
                if newTab {
                    browser.openLocationTab(at: resource.transferLocation, from: sourceBrowser, expecting: saved)
                } else {
                    browser.navigate(to: resource.transferLocation, expecting: saved)
                }
            } else { browser.locateReferencedResource(resource) }
            browser.listFocusRequest = UUID()
        }
    }
}
