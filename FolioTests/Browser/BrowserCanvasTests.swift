import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserCanvasTests {
    @Test func independentCopiesRoundTripAndDeletionCannotReviveAnOldCanvas() throws {
        let suite = "FolioCanvas." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedViewStore(defaults: defaults)
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let views = try #require(BrowserViews(browser: browser, store: store))
        let source = views.source
        browser.viewKind = .canvas
        let file = try #require(browser.visibleItems.first)
        let position = CGPoint(x: 55, y: -112)
        let note = FileCanvas.Note(text: "批注", center: position)
        try store.editCanvas(for: source, viewID: nil) {
            $0.move(file.id, to: position)
            $0.notes.append(note)
        }
        try views.saveAs("甲")
        let first = try #require(views.active)
        #expect(first.canvas == store.canvas(for: source, viewID: nil))
        try views.saveAs("乙")
        let second = try #require(views.active)
        let newPoint = CGPoint(x: 78, y: 20)
        try store.editCanvas(for: source, viewID: second.id) {
            $0.move(file.id, to: newPoint)
            $0.zoom(to: 1.75, around: newPoint)
            $0.notes[0].center.x = 17
        }
        try views.rename(second.id, to: "另一张画布")
        browser.updateFilter(file.name)
        try views.update(second.id)
        try views.select(first.id)
        try store.editCanvas(for: source, viewID: first.id) { $0.remove(file.id) }
        let reopened = SavedViewStore(defaults: defaults)
        let a = try #require(reopened.canvas(for: source, viewID: first.id))
        let b = try #require(reopened.canvas(for: source, viewID: second.id))
        #expect(a.removed == [file.id])
        #expect(a.positions.isEmpty)
        #expect(a.notes == [note])
        #expect(a.scale == 1)
        #expect(b.positions == [file.id: newPoint])
        #expect(b.notes.first?.center.x == 17)
        #expect(b.scale == 1.75)
        #expect(b.screen(newPoint) == newPoint)
        #expect(reopened.canvas(for: source, viewID: nil) == first.canvas)
        #expect(browser.visibleItems.contains { $0.id == file.id })
        try reopened.removeView(first.id, for: source)
        #expect(throws: SavedViewStore.Problem.invalidSource) {
            try reopened.editCanvas(for: source, viewID: first.id) { $0.notes.removeAll() }
        }
        #expect(reopened.canvas(for: source, viewID: first.id) == nil)
        #expect(reopened.canvas(for: source, viewID: second.id) == b)
    }

    @Test func onlyLiveIDsResolveAndRemovingOneDuplicateDoesNotMoveTheOther() throws {
        let first = BrowserItem(id: "one", name: "Photo.jpg", kind: .file)
        let second = BrowserItem(id: "two", name: "Photo.jpg", kind: .file)
        var canvas = FileCanvas()
        let original = try #require(canvas.references([first, second], width: 400).last)
        canvas.move(first.id, to: CGPoint(x: 127, y: -90))
        #expect(canvas.references([second], width: 400).map(\.id) == [second.id])
        canvas.remove(first.id)
        let remaining = canvas.references([first, second], width: 400)
        #expect(remaining.map(\.id) == [second.id])
        #expect(remaining.first?.center == original.center)
        #expect(canvas.references([], width: 400).isEmpty)
        canvas.move(first.id, to: original.center)
        let renamed = BrowserItem(id: first.id, name: "new.jpg", kind: .file)
        let restored = try #require(canvas.references([renamed], width: 400).first)
        #expect(restored.item.name == renamed.name)
        #expect(restored.center == original.center)
    }

    @Test(arguments: BrowserSelectionMode.allCases)
    func switchingToCanvasWithRemovedReferencesDropsOnlyThoseTargets(mode: BrowserSelectionMode) {
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        browser.selectionMode = mode
        browser.select(["notes", "photo-2"], focus: "notes")
        var canvas = FileCanvas()
        canvas.remove("notes")
        canvas.reconcileSelection(in: browser)
        #expect(browser.selectedIDs == ["photo-2"])
        #expect(browser.focusedID != "notes")
        #expect(browser.visibleItems.contains { $0.id == "notes" })
    }

    @Test func zoomKeepsAnchorStableAndDragUsesWorldCoordinates() {
        var canvas = FileCanvas()
        canvas.pan = CGSize(width: -32, height: 12)
        let anchor = CGPoint(x: 120, y: 72)
        let fixed = canvas.world(anchor)
        canvas.zoom(to: 20, around: anchor)
        #expect(canvas.scale == 2)
        #expect(canvas.screen(fixed) == anchor)
        let moved = canvas.world(CGPoint(x: 130, y: 52))
        #expect(moved == CGPoint(x: fixed.x + 5, y: fixed.y - 10))
        canvas.zoom(to: 0, around: anchor)
        #expect(canvas.scale == 0.5)
        #expect(canvas.screen(fixed) == anchor)
        canvas.resetViewport()
        #expect(canvas.screen(fixed) == fixed)
    }

    @Test func searchAndCollectionAreIndependentAndRevokedSearchCannotBeEdited() throws {
        let store = SavedViewStore(defaults: nil)
        var source = FolioSourceKey()
        source.instanceID = "fixture"
        source.sourceID = "local"
        var draft = SearchDraft()
        draft.text = "Report"
        let search = try store.saveSearch(name: "搜索", draft: draft, source: source, currentPath: Data("/".utf8))
        let collection = FileViewSource.location(.collection("collection", source: source))
        try store.editCanvas(for: .search(search.id), viewID: nil) { $0.remove("id") }
        try store.editCanvas(for: collection, viewID: nil) { $0.move("id", to: .zero) }
        #expect(store.canvas(for: .search(search.id), viewID: nil)?.removed == ["id"])
        try store.removeSearch(search.id)
        #expect(store.canvas(for: .search(search.id), viewID: nil) == nil)
        #expect(throws: SavedViewStore.Problem.invalidSource) {
            try store.editCanvas(for: .search(search.id), viewID: nil) { $0.resetViewport() }
        }
        #expect(store.canvas(for: collection, viewID: nil)?.positions == ["id": .zero])
    }
}
