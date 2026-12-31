import Foundation

/// The configuration carries only fixed action IDs. Labels and symbols are presentation data.
enum ToolbarAction: String, Codable, CaseIterable {
    case back, forward, parent, commandCenter, fullSearch
    case reverseSort, sortGroup, hiddenItems, quickFind, resetSort
    case split, switchPane, inspector
    case open, newFolder, newFile, newClipboardFile, rename, delete
    case selectAll, clearSelection, invert
    case copy, move, link, collect, shelf, shelfPanel, history, undo

    var command: BrowserCommand? {
        switch self {
        case .back: .back
        case .forward: .forward
        case .parent: .parent
        case .commandCenter: .commandCenter
        case .fullSearch: .fullSearch("")
        case .reverseSort: .reverseSort
        case .sortGroup: .showSortGroupPanel
        case .hiddenItems: .toggleHiddenItems
        case .quickFind: .toggleQuickFind
        case .resetSort: .resetSortSpec
        case .split: .toggleSplit
        case .switchPane: .switchPane
        case .inspector: nil // Window-local binding, shared with the View menu.
        case .open: .open
        case .newFolder: .name(.newFolder)
        case .newFile: .name(.newFile)
        case .newClipboardFile: .name(.newClipboardFile)
        case .rename: .name(.rename)
        case .delete: .delete
        case .selectAll: .selectAll
        case .clearSelection: .clearSelection
        case .invert: .selection(.invert)
        case .copy: .transfer(.copy)
        case .move: .transfer(.move)
        case .link: .transfer(.createSymlink)
        case .collect: .collect
        case .shelf: .shelfPopover
        case .shelfPanel: .shelfPanel
        case .history: .history
        case .undo: .undoOperation
        }
    }

    var identifier: String {
        switch self {
        case .back: "goBack"
        case .forward: "goForward"
        case .commandCenter: "commandSearch"
        case .reverseSort: "reverseSortOrder"
        case .split: "toggleSplitPane"
        case .inspector: "toggleInspector"
        default: "toolbar-\(rawValue)"
        }
    }

    func label(in layout: PaneLayout? = nil, inspector: Bool = false) -> (title: String, symbol: String) {
        guard let command else { return (inspector ? "隐藏检查器" : "显示检查器", "sidebar.right") }
        let result = command.result(in: layout)
        return (result.title, result.symbol)
    }

    @MainActor
    func isAvailable(in context: CommandContext) -> Bool {
        command?.isAvailable(in: context) ?? true
    }
}
