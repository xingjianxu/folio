import Foundation

/// Only placement overrides and exclusions are stored. A reference is resolved
/// against the current result, never used to reopen a path or grant access.
struct FileCanvas: Codable, Equatable {
    struct Note: Codable, Equatable, Identifiable {
        var id = UUID()
        var text: String
        var center: CGPoint
    }

    var positions: [BrowserItem.ID: CGPoint] = [:]
    var removed: Set<BrowserItem.ID> = []
    var notes: [Note] = []
    var pan: CGSize = .zero
    private(set) var scale: CGFloat = 1

    func screen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scale + pan.width, y: point.y * scale + pan.height)
    }

    func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - pan.width) / scale, y: (point.y - pan.height) / scale)
    }

    mutating func zoom(to value: CGFloat, around anchor: CGPoint) {
        let fixed = world(anchor)
        scale = min(2, max(0.5, value))
        center(fixed, at: anchor)
    }

    mutating func center(_ point: CGPoint, at anchor: CGPoint) {
        pan = CGSize(width: anchor.x - point.x * scale, height: anchor.y - point.y * scale)
    }

    mutating func resetViewport() {
        pan = .zero
        scale = 1
    }

    mutating func move(_ id: BrowserItem.ID, to point: CGPoint) {
        positions[id] = point
        removed.remove(id)
    }

    mutating func remove(_ id: BrowserItem.ID) {
        positions[id] = nil
        removed.insert(id)
    }

    struct Reference: Identifiable {
        let item: BrowserItem
        let center: CGPoint
        var id: BrowserItem.ID { item.id }
    }

    func references(_ items: [BrowserItem], width: CGFloat) -> [Reference] {
        let columns = max(1, Int(width / 152))
        return items.enumerated().compactMap { index, item in
            guard !removed.contains(item.id) else { return nil }
            let initial = CGPoint(x: 76 + 152 * (index % columns), y: 43 + 82 * (index / columns))
            return Reference(item: item, center: positions[item.id] ?? initial)
        }
    }
}

extension FileCanvas {
    /// Switching canvases or invoking a selection command must not leave a
    /// removed reference as the target of a file operation.
    @MainActor
    func excludedSelection(in browser: BrowserState) -> Set<BrowserItem.ID> {
        var ids = removed.filter { browser.isSelected($0) }
        if let focus = browser.focusedID, removed.contains(focus) { ids.insert(focus) }
        return ids
    }

    @MainActor
    func reconcileSelection(in browser: BrowserState) {
        let ids = excludedSelection(in: browser)
        guard !ids.isEmpty else { return }
        if browser.resultSelection != nil, let window = browser.directory?.window {
            browser.updateResult(Set(ids.compactMap(window.index)), selected: false, focus: nil)
        } else {
            browser.select(browser.selectedIDs.subtracting(ids), focus: browser.focusedID, record: false)
        }
        if let focus = browser.focusedID, ids.contains(focus) { browser.focusRow(nil) }
    }
}
