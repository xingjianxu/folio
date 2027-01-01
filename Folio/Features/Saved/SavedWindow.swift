import Foundation

/// Capture only accepted file identities. Never persist an action, pending
/// confirmation, conflict decision, stale progress or cached directory rows.
struct SavedJob: Codable, Hashable {
    let instanceID: String
    let jobID: String
    let requestID: String
    let kind: Int

    init(_ summary: FolioJobSummary) {
        instanceID = summary.instanceID
        jobID = summary.jobID
        requestID = summary.requestID
        kind = summary.kind.rawValue
    }

    var reference: FolioJobSummary {
        var summary = FolioJobSummary()
        summary.instanceID = instanceID
        summary.jobID = jobID
        summary.requestID = requestID
        summary.kind = FolioActionKind(rawValue: kind) ?? .unspecified
        return summary
    }
}

struct SavedTabs<Content: Codable>: Codable {
    struct Entry: Codable {
        let pinned: Bool
        let group: TabGroup?
        let content: Content
    }

    let entries: [Entry]
    let selected: Int

    fileprivate init(single content: Content) {
        entries = [Entry(pinned: false, group: nil, content: content)]
        selected = 0
    }

    init(_ list: TabList, content: (LocationTab) -> Content) {
        entries = list.tabs.map { Entry(pinned: $0.isPinned, group: $0.group, content: content($0)) }
        selected = list.tabs.firstIndex { $0 === list.selectedTab } ?? 0
    }

    // Rebuild with fresh drag IDs. Order, selection and group identities
    // survive a restart, even for groups spread across multiple windows.
    func restore(into list: TabList, apply: (LocationTab, Content) -> Void) {
        for (index, entry) in entries.enumerated() {
            let tab = index == 0 ? list.selectedTab : list.addTab()
            tab.isPinned = entry.pinned
            tab.group = entry.group
            apply(tab, entry.content)
        }
        if list.tabs.indices.contains(selected) { list.selectTab(list.tabs[selected].id) }
    }
}

/// Legacy terminal leaves can occur in both saved windows and layout presets.
/// Decode them only long enough to promote their siblings in the saved tree.
struct SavedTool: Codable {
    private enum Legacy: Decodable { case terminal }
    let content: ToolPane.Content?

    init(_ content: ToolPane.Content) { self.content = content }

    init(from decoder: Decoder) throws {
        if (try? Legacy(from: decoder)) != nil {
            content = nil
        } else {
            content = try ToolPane.Content(from: decoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        try content?.encode(to: encoder)
    }
}

private struct SavedWorkspace: Codable {
    private struct Group: Codable {
        let name: String
        let tint: PaneLinkGroup.Tint
        let source: UUID
    }

    private struct Membership: Codable {
        let group: UUID
        let root: BrowserLocation
        let paused: Bool

        init?(_ link: PaneLink) {
            guard let group = link.group, let root = link.root else { return nil }
            self.group = group.id
            self.root = root
            paused = link.paused
        }
    }

    private struct Leaf: Codable {
        let id: UUID
        let tabs: SavedTabs<SavedBrowser?>?
        var tool: SavedTool?
        var follow: ToolPane.Follow?
        var isFloating: Bool?
        var floatingFrame: CGRect?
        var membership: Membership?
        var selectionOverride: BrowserSelectionMode?

        var hasDestination: Bool {
            guard let tabs, tabs.entries.indices.contains(tabs.selected),
                  let saved = tabs.entries[tabs.selected].content else { return false }
            if let location = saved.location.fileLocation {
                return saved.reference?.location == location
            }
            return FolioConfiguration.usesSamples
        }
    }

    private let tree: PaneTree<Leaf>
    private let groups: [UUID: Group]?
    private let active: UUID
    private let target: UUID?
    private let lockedTargetID: UUID?
    private let inspector: Bool

    init(_ workspace: WorkspaceState) {
        let layout = workspace.layout
        groups = Dictionary(uniqueKeysWithValues: layout.linkGroups.map {
            ($0.id, Group(name: $0.name, tint: $0.tint, source: $0.source))
        })
        tree = layout.root.map { leaf in
            switch leaf {
            case let .browser(pane):
                Leaf(id: pane.id, tabs: SavedTabs(pane) { $0.permanentBrowser.savedBrowser },
                     membership: Membership(pane.link), selectionOverride: pane.selectionOverride)
            case let .tool(tool):
                Leaf(id: tool.id, tabs: nil, tool: SavedTool(tool.content), follow: tool.follow,
                     isFloating: tool.isFloating, floatingFrame: tool.floatingFrame)
            }
        }
        active = layout.activePane.id
        target = layout.previousPane?.id
        lockedTargetID = layout.lockedTargetID
        inspector = workspace.isInspectorPresented
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        inspector = try fields.decodeIfPresent(Bool.self, forKey: .inspector) ?? false
        lockedTargetID = try fields.decodeIfPresent(UUID.self, forKey: .lockedTargetID)
        groups = try fields.decodeIfPresent([UUID: Group].self, forKey: .groups)
        let saved = try fields.decode(PaneTree<Leaf>.self, forKey: .tree)
        let leaves = saved.leaves
        let ids = leaves.map(\.id)
        guard Set(ids).count == ids.count else {
            throw DecodingError.dataCorruptedError(forKey: .tree, in: fields, debugDescription: "重复的面板标识")
        }
        guard !leaves.contains(where: { $0.tabs != nil && $0.tool != nil }) else {
            throw DecodingError.dataCorruptedError(forKey: .tree, in: fields, debugDescription: "面板内容无效")
        }
        let selected = try fields.decodeIfPresent(UUID.self, forKey: .active)
        let browsers = leaves.filter { $0.tabs != nil }
        let fallback = browsers.first { $0.id == selected } ?? browsers.first
        if let fallback, leaves.allSatisfy({ $0.tabs != nil || $0.tool != nil }) {
            tree = saved.keeping { $0.tabs != nil || $0.tool?.content != nil } ?? .leaf(fallback)
            active = fallback.id
            target = try fields.decodeIfPresent(UUID.self, forKey: .target)
        } else {
            // A missing browser must never turn a tool or a replacement
            // directory into the old transfer destination.
            let pane = fallback ?? Leaf(id: UUID(), tabs: SavedTabs(single: nil))
            tree = .leaf(pane)
            active = pane.id
            target = nil
        }
    }

    func restore(into workspace: WorkspaceState, defaultSelection: BrowserSelectionMode,
                 closedTabs: [UUID: [TabList.ClosedTab]]) {
        workspace.isInspectorPresented = inspector
        // Each workspace owns fresh group instances, shared by its members only.
        var links: [UUID: PaneLinkGroup] = [:]
        for (id, group) in groups ?? [:] {
            links[id] = PaneLinkGroup(id: id, name: group.name, tint: group.tint, source: group.source)
        }
        let panes = tree.map { leaf -> PaneLeaf in
            if let tool = leaf.tool?.content {
                let defaultFollow: ToolPane.Follow
                if case .preview = tool { defaultFollow = .independent } else { defaultFollow = .automatic }
                let panel = ToolPane(id: leaf.id, content: tool, follow: leaf.follow ?? defaultFollow)
                panel.isFloating = leaf.isFloating ?? false
                if let frame = leaf.floatingFrame, !frame.isEmpty { panel.floatingFrame = frame }
                return .tool(panel)
            }
            // If the selected tab is gone, keep the lock on the missing
            // identity. A fallback tab must require an explicit new choice.
            let missingTarget = leaf.id == lockedTargetID && !leaf.hasDestination
            let pane = PaneState(id: missingTarget ? UUID() : leaf.id)
            // The old ID still identifies this pane's history within the window.
            pane.closedTabs = closedTabs[leaf.id] ?? []
            pane.spaceSelectionMode = defaultSelection
            pane.selectionOverride = leaf.selectionOverride
            leaf.tabs?.restore(into: pane) { tab, saved in
                if let saved { tab.browser.restore(saved) }
            }
            if let member = leaf.membership, let group = links[member.group] {
                pane.link.restore(group, root: member.root, paused: member.paused, from: pane)
            }
            return .browser(pane)
        }
        workspace.layout.restore(panes, active: active, target: target, lockedTargetID: lockedTargetID)
    }
}

/// The job references belong to the window, independently of its spaces.
struct SavedWindow: Codable {
    var bottomPanelHeight: CGFloat?
    var bottomPanelRatio: CGFloat?
    private(set) var activeSpaceID: UUID
    private var scenes: [UUID: SavedWorkspace]
    private(set) var jobs: Set<SavedJob>

    init(_ workspace: WorkspaceState, spaceID: UUID, jobs: Set<SavedJob> = []) {
        activeSpaceID = spaceID
        scenes = [spaceID: SavedWorkspace(workspace)]
        self.jobs = jobs
    }

    /// Version 3 stored several layouts per space. Only the selected layout
    /// keeps the original ID, including its scoped resources and shortcuts.
    struct Legacy: Decodable {
        let bottomPanelHeight: CGFloat?
        let activeSpaceID: UUID
        fileprivate let scenes: [UUID: SavedTabs<SavedWorkspace>]
        let jobs: Set<SavedJob>
    }

    init(migrating old: Legacy, spaces: inout [SpaceConfiguration], originalIDs: Set<UUID>) throws {
        guard old.scenes[old.activeSpaceID] != nil, originalIDs.isSuperset(of: old.scenes.keys) else {
            throw WindowSessionStore.Failure.invalidSpace
        }
        activeSpaceID = old.activeSpaceID
        bottomPanelHeight = old.bottomPanelHeight
        jobs = old.jobs
        scenes = [:]
        for index in spaces.indices {
            let space = spaces[index]
            guard let layouts = old.scenes[space.id] else { continue }
            guard layouts.entries.indices.contains(layouts.selected) else { throw WindowSessionStore.Failure.invalidSpace }
            let current = layouts.entries[layouts.selected]
            scenes[space.id] = current.content
            // Multiple windows can share a configuration. Keep any pin and the first group.
            if current.pinned { spaces[index].isPinned = true }
            if spaces[index].group == nil { spaces[index].group = current.group }
            var number = 2
            for (offset, entry) in layouts.entries.enumerated() where offset != layouts.selected {
                var name: String
                repeat {
                    name = "\(space.name) \(number)"
                    number += 1
                } while spaces.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
                var extra = SpaceConfiguration(name: name, color: space.color, icon: space.icon,
                                               favoriteScope: space.favoriteScope)
                extra.defaultSelection = space.defaultSelection
                extra.group = entry.group
                extra.isPinned = entry.pinned
                spaces.append(extra)
                scenes[extra.id] = entry.content
            }
        }
    }

    func isValid(in spaceIDs: Set<UUID>) -> Bool {
        scenes[activeSpaceID] != nil && spaceIDs.isSuperset(of: scenes.keys)
    }

    mutating func capture(_ workspace: WorkspaceState, jobs: Set<SavedJob>) {
        scenes[activeSpaceID] = SavedWorkspace(workspace)
        self.jobs = jobs
    }

    mutating func activate(_ id: UUID) {
        if scenes[id] == nil {
            scenes[id] = SavedWorkspace(WorkspaceState())
        }
        activeSpaceID = id
    }

    func contains(_ spaceID: UUID) -> Bool { scenes[spaceID] != nil }

    /// Move only this space's layout. A destination that already used this
    /// space gives its previous layout back to the source window.
    mutating func moveLayout(to destination: inout SavedWindow) {
        destination.activate(activeSpaceID)
        swap(&scenes[activeSpaceID], &destination.scenes[activeSpaceID])
    }

    mutating func remove(_ id: UUID, fallback: UUID) {
        if activeSpaceID == id { activate(fallback) }
        scenes.removeValue(forKey: id)
    }

    func restore(defaultSelection: BrowserSelectionMode = .standard,
                 closedTabs: [UUID: [TabList.ClosedTab]] = [:]) -> WorkspaceState {
        let workspace = WorkspaceState(spaceID: activeSpaceID, defaultSelection: defaultSelection)
        scenes[activeSpaceID]?.restore(into: workspace, defaultSelection: defaultSelection, closedTabs: closedTabs)
        return workspace
    }
}
