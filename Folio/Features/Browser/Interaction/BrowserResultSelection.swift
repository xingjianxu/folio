import Foundation

/// Absolute rows are meaningful only for the exact directory snapshot. Keep this
/// separate from explicit IDs so consumers that require every file (clipboard,
/// deletion, drag, …) can never accidentally act on just the cached pages.
struct BrowserResultSelection: Equatable {
    let windowID: UUID
    let directoryID: FolioResourceID
    let version: UInt64
    let total: Int
    var excluded = Set<Int>()

    var count: Int { total - excluded.count }

    var request: FolioResultSelection {
        var result = FolioResultSelection()
        result.directoryID = directoryID
        result.version = version
        result.total = Int64(total)
        result.excludedRows = excluded.sorted().map(Int64.init)
        return result
    }

    func matches(_ directory: BrowserDirectory?) -> Bool {
        directory?.window?.id == windowID && directory?.resource?.id == directoryID && directory?.window?.version == version
            && directory?.window?.total == total
    }
}

extension BrowserState {
    var selectedCount: Int { resultSelection?.count ?? selectedIDs.count }

    // A failed filter leaves the last readable rows on screen for correction.
    // Do not authorize operations against them or a partially loaded selection.
    var selectionIsCurrent: Bool {
        currentLocation != nil && requestID == nil && pendingSelection == nil && failedLocation == nil &&
            filterError == nil && errorMessage == nil && !outlineSelectionStale &&
            (resultSelection?.matches(directory) ?? true)
    }

    var wholeResult: BrowserResultSelection? {
        guard !outlineActive, let window = directory?.window, window.total > DirectoryWindow.selectionLimit,
              let folder = directory?.resource, folder.address.local.kind == .directory,
              requestID == nil, pendingSelection == nil, filterError == nil else { return nil }
        return BrowserResultSelection(windowID: window.id, directoryID: folder.id, version: window.version, total: window.total)
    }

    var selectedPositions: Set<Int> {
        if outlineActive { return Set(selectedIDs.compactMap { outline.rows.positions[$0] }) }
        guard let resultSelection, let window = directory?.window else { return Set(selectedRows.keys) }
        var positions = Set<Int>()
        for (start, block) in window.blocks {
            positions.formUnion(start..<(start + block.count))
        }
        return positions.subtracting(resultSelection.excluded)
    }

    func isSelected(_ id: BrowserItem.ID) -> Bool {
        guard let resultSelection else { return selectedIDs.contains(id) }
        guard let index = listing.index(of: id) else { return false }
        return !resultSelection.excluded.contains(index)
    }

    func updateResult(_ rows: Set<Int>, selected: Bool, focus: BrowserItem.ID?) {
        guard var resultSelection, resultSelection.matches(directory),
              rows.allSatisfy({ directory?.window?[$0] != nil }) else { return }
        if selected { resultSelection.excluded.subtract(rows) }
        else { resultSelection.excluded.formUnion(rows) }
        selectResult(resultSelection, focus: focus)
    }
}
