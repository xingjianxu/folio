import Foundation
import Testing
@testable import Folio

@MainActor
struct ProfessionalSelectionTests {
    @Test func focusAndPreviewDoNotChangeFileOperations() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt", "C.txt"]) { browser, folder in
            let files = browser.visibleItems.filter { $0.kind == .file }
            browser.selectionMode = .professional
            browser.toggleFocusedSelection()
            #expect(browser.selectedIDs.isEmpty)
            browser.focusRow(files[0].id)
            browser.toggleFocusedSelection()
            browser.focusRow(files[1].id)
            #expect(browser.selectedItems.map(\.name) == ["A.txt"])
            let preview = try #require(LocalPreview(browser: browser))
            #expect(preview.url(in: browser) == folder.appending(path: "B.txt"))
            preview.move(by: 1, in: browser)
            #expect(browser.focusedID == files[2].id)
            #expect(browser.selectedItems.map(\.name) == ["A.txt"])
            preview.restore()
            #expect(browser.focusedID == files[1].id)
            browser.toggleFocusedSelection()
            #expect(browser.selectedItems.map(\.name) == ["A.txt", "B.txt"])
            browser.toggleFocusedSelection()
            #expect(browser.selectedItems.map(\.name) == ["A.txt"])
            #expect(browser.focusedID == files[1].id)
            try FileManager.default.removeItem(at: folder.appending(path: "B.txt"))
            browser.retryLoad()
            await browser.loadPending()
            #expect(browser.focusedID == nil)
            browser.toggleFocusedSelection()
            #expect(browser.selectedItems.map(\.name) == ["A.txt"])
        }
    }

    @Test func aStrokeReversesWithoutTogglingAndUndoesInOneStep() throws {
        let browser = BrowserState()
        browser.selectionMode = .professional
        browser.select(["notes", "photo-10"])
        var stroke = try #require(SelectionStroke(browser: browser, row: 1))
        stroke.extend(to: 3, in: browser)
        stroke.extend(to: 1, in: browser)
        #expect(browser.selectedItems.map(\.id) == ["notes", "photo-2", "photo-10", "report"])
        #expect(browser.focusedID == "photo-2")
        browser.useSelectionTool(.undo)
        #expect(browser.selectedIDs == ["notes", "photo-10"])
        browser.useSelectionTool(.redo)
        #expect(browser.selectedIDs.count == 4)
        var clearing = try #require(SelectionStroke(browser: browser, row: 3))
        clearing.extend(to: 1, in: browser)
        clearing.extend(to: 2, in: browser)
        #expect(browser.selectedIDs == ["notes"])
        #expect(browser.focusedID == "photo-10")
        browser.useSelectionTool(.undo)
        #expect(browser.selectedIDs.count == 4)
    }

    @Test func staleAndOutOfScopeStrokesCannotSelectOtherItems() throws {
        let browser = BrowserState()
        #expect(SelectionStroke(browser: browser, row: 1) == nil)
        browser.selectionMode = .professional
        #expect(SelectionStroke(browser: browser, row: -1) == nil)
        var stroke = try #require(SelectionStroke(browser: browser, row: 0))
        #expect(browser.focusedID == "notes" && browser.selectedIDs.isEmpty)
        stroke.extend(to: 15, in: browser)
        browser.reverseSortOrder()
        stroke.extend(to: 1, in: browser)
        #expect(browser.selectedIDs.isEmpty)
        browser.toggleFocusedSelection()
        browser.toggleQuickFind()
        browser.updateFilter("10")
        #expect(browser.focusedID == "photo-10")
        #expect(browser.selectedIDs == ["notes"])
        browser.updateFilter("")
        browser.selectionMode = .standard
        browser.toggleFocusedSelection()
        browser.focusRow("report")
        #expect(browser.selectedIDs == ["report"])
    }

    @Test func newAndMovedTasksFollowTheReceivingSpaceWithoutLosingOverrides() throws {
        let source = WorkspaceState(defaultSelection: .professional)
        let target = WorkspaceState(defaultSelection: .checkbox)
        let task = source.addTab()
        #expect(task.browser.selectionMode == .professional)
        task.activePane.selectionMode = .standard
        task.layout.toggleSplit()
        #expect(task.browser.selectionMode == .professional)
        #expect(source.transferTab(task.id, to: target, before: nil))
        #expect(task.layout.left.selectionMode == .standard)
        #expect(task.browser.selectionMode == .checkbox)
        source.closeTab(source.selectedTab.id)
        #expect(source.selectedTab.browser.selectionMode == .professional)
    }

    @Test func oldScenesKeepChecksAndInheritTheNewSpaceDefault() throws {
        let workspace = WorkspaceState()
        workspace.selectedTab.activePane.selectionMode = .checkbox
        workspace.selectedTab.layout.toggleSplit()
        workspace.selectedTab.activePane.selectionMode = .standard
        let saved = SavedWindow(workspace, spaceID: UUID())
        let json = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
            .replacingOccurrences(of: "selectionOverride", with: "selectionMode")
        let restored = try JSONDecoder().decode(SavedWindow.self, from: Data(json.utf8))
        let layout = restored.restore(defaultSelection: .professional).selectedTab.layout
        #expect(layout.left.selectionMode == .checkbox)
        #expect(layout.activePane.selectionMode == .professional)
    }

    @Test func sharedDefaultsRespectExplicitModesAndSurviveRestoration() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "windows.json")
        let store = try WindowSessionStore(url: url)
        let id = UUID()
        let first = store.open(id, multiple: true) { _ in }
        let second = store.open(UUID(), multiple: true) { _ in }
        var space = first.space
        let left = first.workspace.selectedTab.activePane
        left.addTab()
        first.workspace.selectedTab.layout.toggleSplit()
        let right = first.workspace.selectedTab.activePane
        right.selectionMode = .standard
        space.defaultSelection = .professional
        try store.updateSpace(space)
        #expect(left.tabs.allSatisfy { $0.browser.selectionMode == .professional })
        #expect(right.selectionMode == .standard)
        #expect(second.workspace.selectedTab.browser.selectionMode == .professional)
        left.browser.focusRow("notes")
        left.browser.toggleFocusedSelection()
        left.browser.focusRow("report")
        let other = SpaceConfiguration(name: "Studio")
        try store.addSpace(other, activatingIn: first)
        #expect(first.workspace.selectedTab.browser.selectionMode == .standard)
        try store.activate(space.id, in: first)
        store.terminate()
        let reopened = try WindowSessionStore(url: url).open(id, multiple: true) { _ in }
        let layout = reopened.workspace.selectedTab.layout
        #expect(layout.left.browser.selectionMode == .professional)
        #expect(layout.left.browser.selectedIDs == ["notes"])
        #expect(layout.left.browser.focusedID == "report")
        #expect(layout.activePane.selectionOverride == .standard)
        layout.activePane.selectionOverride = nil
        #expect(layout.activePane.browser.selectionMode == .professional)
    }
}
