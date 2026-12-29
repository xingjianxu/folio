import Foundation
import Observation

@Observable
final class TaskTab: WorkspaceTab {
    let id = UUID()
    var isPinned = false
    var group: TabGroup?
    let layout = PaneLayout()
    var activePane: PaneState { layout.activePane }
    var browser: BrowserState { activePane.browser }
    var isInspectorPresented = false
}

final class WorkspaceState: TabList<TaskTab> {
    var defaultSelection: BrowserSelectionMode {
        didSet { tabs.forEach(applyDefault) }
    }

    init(defaultSelection: BrowserSelectionMode = .standard) {
        self.defaultSelection = defaultSelection
        super.init(replacesLastTab: true)
        applyDefault(to: selectedTab)
    }

    private func applyDefault(to task: TaskTab) {
        for pane in task.layout.panes { pane.spaceSelectionMode = defaultSelection }
    }

    @discardableResult
    override func addTab() -> TaskTab {
        let tab = super.addTab()
        applyDefault(to: tab)
        return tab
    }

    override func closeTab(_ id: UUID) {
        super.closeTab(id)
        // Closing the last task creates a replacement.
        applyDefault(to: selectedTab)
    }

    @discardableResult
    override func transferTab(_ id: UUID, to destination: TabList<TaskTab>, before targetID: UUID?) -> Bool {
        guard super.transferTab(id, to: destination, before: targetID) else { return false }
        if let workspace = destination as? WorkspaceState {
            workspace.applyDefault(to: workspace.selectedTab)
        }
        return true
    }
}
