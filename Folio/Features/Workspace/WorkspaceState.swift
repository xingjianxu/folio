import Foundation
import Observation

/// The browsing state of one workspace in one window.
@Observable
final class WorkspaceState: Identifiable {
    let id = UUID()
    let spaceID: UUID
    let layout = PaneLayout()
    var activePane: PaneState { layout.activePane }
    var browser: BrowserState { activePane.browser }
    var isInspectorPresented = false
    var defaultSelection: BrowserSelectionMode {
        didSet {
            for pane in layout.panes { pane.spaceSelectionMode = defaultSelection }
        }
    }

    init(spaceID: UUID = UUID(), defaultSelection: BrowserSelectionMode = .standard) {
        self.spaceID = spaceID
        self.defaultSelection = defaultSelection
        activePane.spaceSelectionMode = defaultSelection
    }
}
