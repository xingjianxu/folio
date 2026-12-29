import Foundation

enum BrowserSelectionMode: String, Codable, CaseIterable {
    case standard, checkbox, professional

    var title: String {
        switch self {
        case .standard: "标准选择"
        case .checkbox: "复选框选择"
        case .professional: "专业选择"
        }
    }

    var separatesFocus: Bool { self != .standard }
}

/// A tab owns a separate history for each visited directory. Rows and cached
/// resources must never survive here across a sort, filter or directory event.
struct SelectionHistory {
    struct Entry {
        let ids: Set<BrowserItem.ID>
        let focus: BrowserItem.ID?
    }

    private(set) var saved: Entry?
    private(set) var undo: [Entry] = []
    private(set) var redo: [Entry] = []

    mutating func save(_ entry: Entry) { saved = entry }

    mutating func record(_ previous: Entry) {
        undo.append(previous)
        if undo.count > 32 { undo.removeFirst() }
        redo.removeAll()
    }

    mutating func step(back: Bool, from current: Entry) -> Entry? {
        if back {
            guard let prior = undo.popLast() else { return nil }
            redo.append(current)
            return prior
        }
        guard let next = redo.popLast() else { return nil }
        undo.append(current)
        return next
    }
}

enum SelectionTool: String, CaseIterable {
    case all, invert, matches, sameExtension, sameName, sameSize, sameDay, sameKind, sameVisibility
    case save, restore, undo, redo

    var label: (String, String) {
        switch self {
        case .all: ("全选", "checkmark.circle")
        case .invert: ("反选", "circle.lefthalf.filled")
        case .matches: ("选择匹配项", "line.3.horizontal.decrease.circle")
        case .sameExtension: ("选择相同扩展名", "doc.on.doc")
        case .sameName: ("选择相同主文件名", "textformat")
        case .sameSize: ("选择相同大小", "internaldrive")
        case .sameDay: ("选择同日修改的项目", "calendar")
        case .sameKind: ("选择相同种类", "folder")
        case .sameVisibility: ("选择相同隐藏属性", "eye")
        case .save: ("保存选区", "bookmark")
        case .restore: ("恢复选区", "bookmark.fill")
        case .undo: ("撤销选择", "arrow.uturn.backward")
        case .redo: ("重做选择", "arrow.uturn.forward")
        }
    }

    func isAvailable(in browser: BrowserState) -> Bool {
        if self == .all, browser.wholeResult != nil { return true }
        guard browser.canCompleteSelection else { return false }
        switch self {
        case .save: return !browser.selectedIDs.isEmpty
        case .restore: return browser.selectionHistory.saved != nil
        case .undo: return !browser.selectionHistory.undo.isEmpty
        case .redo: return !browser.selectionHistory.redo.isEmpty
        case .all, .invert: return !browser.visibleItems.isEmpty
        case .matches: return !browser.filterQuery.isEmpty
        default:
            guard let reference = browser.focusedItem else { return false }
            return similar(reference, to: reference)
        }
    }

    func similar(_ item: BrowserItem, to reference: BrowserItem) -> Bool {
        switch self {
        case .sameExtension, .sameName:
            guard reference.kind != .directory, item.kind != .directory else { return false }
            let a = item.name as NSString, b = reference.name as NSString
            if self == .sameExtension {
                return a.pathExtension.caseInsensitiveCompare(b.pathExtension) == .orderedSame
            }
            return a.deletingPathExtension.caseInsensitiveCompare(b.deletingPathExtension) == .orderedSame
        case .sameSize:
            return reference.kind == .file && item.kind == .file &&
                reference.byteCount != nil && reference.byteCount == item.byteCount
        case .sameDay:
            guard let day = reference.modifiedAt, let date = item.modifiedAt else { return false }
            return Calendar.current.isDate(day, inSameDayAs: date)
        case .sameKind:
            return reference.kind == item.kind && reference.resource?.address.local.kind == item.resource?.address.local.kind
        case .sameVisibility: return reference.isHidden == item.isHidden
        default: return false
        }
    }
}

extension BrowserState {
    var focusedItem: BrowserItem? {
        guard let focusedID else { return nil }
        return visibleItems.first { $0.id == focusedID } ?? selectedRows.values.first { $0.id == focusedID }
    }

    var focusedRow: Int? {
        guard let focusedID else { return nil }
        if outlineActive { return outlineIndex(of: focusedID) }
        if let window = directory?.window {
            return window.index(of: focusedID) ?? selectedRows.first { $0.value.id == focusedID }?.key
        }
        return visibleItems.firstIndex { $0.id == focusedID }
    }

    func setChecked(_ checked: Bool, for id: BrowserItem.ID) {
        guard selectionMode == .checkbox, visibleItems.contains(where: { $0.id == id }) else { return }
        if resultSelection != nil, let index = directory?.window?.index(of: id) {
            updateResult([index], selected: checked, focus: id)
            return
        }
        var ids = selectedIDs
        if checked { ids.insert(id) } else { ids.remove(id) }
        select(ids, focus: id)
    }

    func toggleFocusedSelection() {
        guard selectionMode == .professional, let id = focusedItem?.id else { return }
        if resultSelection != nil, let index = focusedRow {
            updateResult([index], selected: !isSelected(id), focus: id)
            return
        }
        var ids = selectedIDs
        if !ids.insert(id).inserted { ids.remove(id) }
        select(ids, focus: id)
    }

    var selectionEntry: SelectionHistory.Entry {
        .init(ids: selectedIDs, focus: focusedID)
    }

    func useSelectionTool(_ tool: SelectionTool) {
        guard tool.isAvailable(in: self) else { return }
        if tool == .all, let wholeResult {
            selectResult(wholeResult, focus: focusedID)
            return
        }
        if tool != .save, deferSelectionIfNeeded(tool) { return }
        switch tool {
        case .all:
            select(Set(visibleItems.map(\.id)))
        case .save:
            selectionHistory.save(selectionEntry)
        case .restore:
            if let saved = selectionHistory.saved { select(saved.ids, focus: saved.focus) }
        case .undo, .redo:
            if let entry = selectionHistory.step(back: tool == .undo, from: selectionEntry) {
                select(entry.ids, focus: entry.focus, record: false)
            }
        case .invert:
            select(Set(visibleItems.map(\.id)).subtracting(selectedIDs))
        case .matches:
            // Reuse the directory's matcher, including zero-width regex matches.
            // Folders retained by “过滤文件夹” are not necessarily matches.
            let ids = Set(visibleItems.filter { matchRanges(for: $0) != nil }.map(\.id))
            select(ids, focus: focusedID.flatMap { ids.contains($0) ? $0 : nil })
        default:
            guard let reference = focusedItem else { return }
            select(Set(visibleItems.filter { tool.similar($0, to: reference) }.map(\.id)), focus: reference.id)
        }
    }
}

/// One stroke paints or clears every crossed row according to the first row.
/// Revisiting a row is idempotent and the whole stroke is one undo step.
struct SelectionStroke {
    private let selecting: Bool
    private let location: BrowserLocation
    private let version: UInt64?
    private let cursor: FolioEventCursor?
    private let ascending: Bool
    private let filter: String
    private var lastRow: Int
    private var started = false
    private var previous: SelectionHistory.Entry
    private var result: BrowserResultSelection?

    init?(browser: BrowserState, row: Int) {
        guard let item = browser.item(at: row) else { return nil }
        self.init(browser: browser, row: row, item: item)
    }

    init?(browser: BrowserState, row: Int, item: BrowserItem) {
        guard browser.selectionMode == .professional, let directory = browser.directory,
              browser.requestID == nil else { return nil }
        selecting = !browser.isSelected(item.id)
        result = browser.resultSelection
        location = directory.location
        version = directory.window?.version
        cursor = directory.cursor
        ascending = browser.isAscending
        filter = browser.filterQuery
        lastRow = row
        // A click, even on the mark, only moves focus. Begin selection
        // when the pointer actually crosses into another row.
        browser.focusRow(item.id)
        previous = browser.selectionEntry
    }

    mutating func extend(to row: Int, in browser: BrowserState) {
        extend(to: row, in: browser, itemAtRow: browser.item(at:))
    }

    mutating func extend(to row: Int, in browser: BrowserState, itemAtRow: (Int) -> BrowserItem?,
                         skipsGroupHeaders: Bool = false) {
        guard row != lastRow, browser.selectionMode == .professional,
              browser.requestID == nil, browser.currentLocation == location,
              browser.directory?.window?.version == version, browser.directory?.cursor == cursor,
              browser.isAscending == ascending, browser.filterQuery == filter,
              browser.resultSelection == result, browser.selectedIDs == previous.ids, browser.focusedID == previous.focus,
              // A child read can shift rows without changing the root cursor.
              // Loading another page alone does not move the previous item.
              itemAtRow(lastRow)?.id == previous.focus,
              let item = itemAtRow(row) else { return }
        let range = min(lastRow, row)...max(lastRow, row)
        if result != nil {
            browser.updateResult(Set(range), selected: selecting, focus: item.id)
            result = browser.resultSelection
            previous = browser.selectionEntry
            lastRow = row
            return
        }
        var ids = browser.selectedIDs
        for index in range {
            guard let crossed = itemAtRow(index) else {
                // Grouped rows are fully materialized. In a paged list a
                // missing item is an unresolved resource, so stop the stroke.
                if skipsGroupHeaders { continue }
                return
            }
            if selecting { ids.insert(crossed.id) } else { ids.remove(crossed.id) }
        }
        browser.select(ids, focus: item.id, record: !started)
        started = true
        lastRow = row
        previous = browser.selectionEntry
    }
}
