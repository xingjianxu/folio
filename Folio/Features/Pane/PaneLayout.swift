import Foundation
import Observation

@Observable
final class PaneLayout {
    @MainActor @ObservationIgnored lazy var terminals = FolioConfiguration.usesSamples ? TerminalSessions() : TerminalSessions.shared
    private(set) var root: PaneTree<PaneLeaf>
    private(set) var activePane: PaneState
    private(set) var previousPane: PaneState?
    private(set) var lockedTargetID: UUID?

    // A missing lock is different from a lock on a pane that has closed.
    // Keep the latter until an explicit choice, even in a single-pane layout.
    var targetPane: PaneState? {
        guard let lockedTargetID else { return previousPane }
        return panes.first { $0.id == lockedTargetID && $0 !== activePane }
    }

    private(set) var isMaximized = false

    init() {
        let pane = PaneState()
        root = .leaf(.browser(pane))
        activePane = pane
    }

    var panes: [PaneState] { root.leaves.compactMap(\.browserPane) }
    var floatingTools: [ToolPane] { root.leaves.compactMap(\.floatingTool) }
    var dockedRoot: PaneTree<PaneLeaf> { root.docked ?? .leaf(.browser(activePane)) }
    var hasTools: Bool { dockedRoot.leaves.contains { $0.browserPane == nil } }
    var isSplit: Bool { if case .split = dockedRoot { true } else { false } }

    func position(of pane: PaneState) -> String {
        if case let .split(divider, .leaf(first), .leaf(_)) = dockedRoot {
            switch divider.axis {
            case .horizontal: return pane === first.browserPane ? "左栏" : "右栏"
            case .vertical: return pane === first.browserPane ? "上栏" : "下栏"
            }
        }
        guard let index = panes.firstIndex(where: { $0 === pane }) else { return "浏览面板" }
        return "面板 \(index + 1)"
    }

    func pane(showing browser: BrowserState) -> PaneState? {
        panes.first { $0.browser === browser }
    }

    func restore(_ tree: PaneTree<PaneLeaf>, active: UUID, target: UUID?, lockedTargetID: UUID? = nil) {
        let browsers = tree.leaves.compactMap(\.browserPane)
        guard let fallback = browsers.first else { return }
        isMaximized = false
        root = tree
        activePane = browsers.first { $0.id == active } ?? fallback
        self.lockedTargetID = lockedTargetID
        previousPane = browsers.first { $0.id == target && $0 !== activePane }
            ?? browsers.first { $0 !== activePane }
    }

    @discardableResult
    func split(_ pane: PaneState, along axis: PaneAxis) -> PaneState? {
        guard panes.contains(where: { $0 === pane }) else { return nil }
        let added = PaneState()
        added.spaceSelectionMode = pane.spaceSelectionMode
        insert(.browser(added), beside: .browser(pane), along: axis)
        activate(added)
        return added
    }

    @discardableResult
    func openTool(_ content: ToolPane.Content) -> ToolPane {
        let added = ToolPane(content: content)
        // Stack tools on the right so opening a second preview keeps
        // the original browser and both previews visible in a small window.
        if content == .terminal {
            insert(.tool(added), beside: .browser(activePane), along: .vertical)
        } else if let last = root.leaves.last(where: { $0.browserPane == nil }) {
            insert(.tool(added), beside: last, along: .vertical)
        } else {
            insert(.tool(added), beside: .browser(activePane), along: .horizontal)
        }
        return added
    }

    /// Resolve the target in the live tree before detaching anything. A tab
    /// can split its own pane as long as another tab stays in that pane.
    func dock(_ tabID: UUID, from source: PaneState, at edge: PaneEdge, of leafID: UUID) -> Bool {
        guard let leaf = dockedRoot.leaves.first(where: { $0.id == leafID }),
              !isMaximized || leaf.browserPane === activePane,
              let tab = source.detachTab(tabID) else { return false }
        let added = PaneState(docking: tab, mode: source.selectionOverride, defaultMode: activePane.spaceSelectionMode)
        insert(.browser(added), beside: leaf, along: edge.axis, before: edge.isFirst)
        activate(added)
        return true
    }

    private func insert(_ added: PaneLeaf, beside leaf: PaneLeaf, along axis: PaneAxis, before: Bool = false) {
        let branch = PaneTree.split(PaneDivider(axis: axis), first: .leaf(before ? added : leaf),
                                    second: .leaf(before ? leaf : added))
        guard let tree = root.replacing(leaf.id, with: branch) else { return }
        isMaximized = false
        root = tree
    }

    func setFloating(_ floating: Bool, for tool: ToolPane) {
        guard root.leaves.contains(where: {
            if case let .tool(member) = $0 { member === tool } else { false }
        }) else { return }
        isMaximized = false
        tool.isFloating = floating
    }

    func closeTool(_ tool: ToolPane) {
        guard root.leaves.contains(where: { $0.id == tool.id && $0.browserPane == nil }),
              let tree = root.replacing(tool.id, with: nil) else { return }
        isMaximized = false
        root = tree
    }

    func close(_ pane: PaneState) {
        let browsers = panes
        guard browsers.count > 1, let index = browsers.firstIndex(where: { $0 === pane }),
              let tree = root.replacing(pane.id, with: nil) else { return }
        isMaximized = false
        root = tree
        let remaining = panes
        if activePane === pane {
            activePane = remaining[min(index, remaining.count - 1)]
        }
        if previousPane === pane || previousPane === activePane {
            previousPane = remaining.first { $0 !== activePane }
        }
    }

    func activate(_ pane: PaneState) {
        guard pane !== activePane, panes.contains(where: { $0 === pane }) else { return }
        isMaximized = false
        previousPane = activePane
        activePane = pane
        pane.link.group?.source = pane.id
    }

    func lockTarget(_ pane: PaneState) {
        guard pane !== activePane, panes.contains(where: { $0 === pane }),
              PaneDirection(source: activePane.browser, target: pane.browser).targetProblem == nil else { return }
        lockedTargetID = pane.id
    }

    func unlockTarget() {
        lockedTargetID = nil
    }

    func swapDirection() {
        guard let targetPane else { return }
        if lockedTargetID != nil { lockedTargetID = activePane.id }
        activate(targetPane)
    }

    func switchPane() {
        // Moving keyboard focus must not move a lock as an explicit swap does.
        guard lockedTargetID != nil else { return swapDirection() }
        let browsers = panes
        guard let index = browsers.firstIndex(where: { $0 === activePane }) else { return }
        activate(browsers[(index + 1) % browsers.count])
    }

    func toggleSplit() {
        if isSplit {
            isMaximized = false
            root = root.keeping { $0.browserPane === activePane || $0.floatingTool != nil }
                ?? .leaf(.browser(activePane))
            previousPane = nil
        } else {
            split(activePane, along: .horizontal)
        }
    }

    func toggleMaximized() {
        guard isSplit else { return }
        isMaximized.toggle()
    }

    func swapPositions() {
        guard let targetPane else { return }
        isMaximized = false
        root = root.map { pane in
            if pane.browserPane === activePane { return .browser(targetPane) }
            if pane.browserPane === targetPane { return .browser(activePane) }
            return pane
        }
    }

    func setSizeLock(_ side: PaneDivider.Side?, on divider: UUID, available: CGFloat) {
        guard !isMaximized, available.isFinite, available > 0 else { return }
        root.updateDivider(divider) { divider, first, second in
            divider.setLock(side, available: available, first: first, second: second)
        }
    }

    func resize(_ divider: UUID, to ratio: CGFloat, available: CGFloat) {
        guard !isMaximized, available > 0, available.isFinite, ratio.isFinite else { return }
        root.updateDivider(divider) { divider, first, second in
            guard divider.sizeLock == nil else { return }
            divider.ratio = ratio
            divider.ratio = divider.length(available: available, first: first, second: second) / available
        }
    }

    func equalize(_ divider: UUID) {
        guard !isMaximized else { return }
        root.updateDivider(divider) { divider, _, _ in
            // Store equal shares even when minimum sizes constrain today's layout.
            if divider.sizeLock == nil { divider.ratio = 0.5 }
        }
    }

    // Root split conveniences for existing two-pane callers.
    var left: PaneState { panes.first ?? activePane }
    var right: PaneState? {
        guard case let .split(_, _, second) = dockedRoot else { return nil }
        return second.leaves.compactMap(\.browserPane).first
    }

    var splitRatio: CGFloat {
        guard case let .split(divider, _, _) = dockedRoot else { return 0.5 }
        return divider.ratio
    }

    func restoreSplitRatio(_ ratio: CGFloat) {
        guard case let .split(divider, _, _) = dockedRoot, ratio > 0, ratio < 1 else { return }
        root.updateDivider(divider.id) { divider, _, _ in divider.ratio = ratio }
    }

    func resize(to ratio: CGFloat, available width: CGFloat) {
        guard case let .split(divider, _, _) = dockedRoot else { return }
        resize(divider.id, to: ratio, available: width)
    }

    func leftWidth(available width: CGFloat, ratio: CGFloat) -> CGFloat {
        guard case let .split(divider, first, second) = dockedRoot else { return width }
        var requested = divider
        requested.ratio = ratio
        return requested.length(available: width, first: first.minimumSize, second: second.minimumSize)
    }
}
