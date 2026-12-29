import Foundation
import Testing
@testable import Folio

@MainActor
struct CheckboxSelectionTests {
    @Test func panesOwnModesWhileTabsOwnChecksAndFocus() throws {
        let pane = PaneState()
        let original = pane.selectedTab
        let other = PaneState()
        #expect(pane.selectionMode == .standard)
        pane.browser.select(["notes"])
        pane.selectionMode = .checkbox
        pane.browser.setChecked(true, for: "report")
        pane.browser.focusRow("photo-2")
        let added = pane.addTab()
        #expect(added.browser.selectionMode == .checkbox)
        #expect(added.selectedIDs.isEmpty)
        added.browser.setChecked(true, for: "photo-10")
        pane.selectTab(original.id)
        #expect(pane.browser.selectedIDs == ["notes", "report"])
        #expect(pane.browser.focusedID == "photo-2")
        #expect(try #require(SamplePreview(browser: pane.browser)).item.id == "photo-2")
        #expect(PanePreview(selectionIn: pane.browser) == .sample(SampleDirectorySource.root, "photo-2"))
        #expect(other.selectionMode == .standard)
        #expect(pane.transferTab(original.id, to: other, before: nil))
        #expect(other.browser.selectionMode == .standard)
        #expect(other.browser.selectedIDs == ["notes", "report"])
        #expect(other.browser.focusedID == "notes")
        #expect(pane.browser.selectedIDs == ["photo-10"])
        pane.selectionMode = .standard
        pane.browser.focusRow("report")
        #expect(pane.browser.selectedIDs == ["report"])
    }

    @Test func spaceSceneRestoresPaneModeAndIndependentFocus() throws {
        let workspace = WorkspaceState()
        let left = workspace.selectedTab.activePane
        left.selectionMode = .checkbox
        left.browser.setChecked(true, for: "notes")
        left.browser.focusRow("report")
        left.addTab().browser.setChecked(true, for: "photo-2")
        workspace.selectedTab.layout.toggleSplit()
        let space = UUID()
        var saved = SavedWindow(workspace, spaceID: space)
        saved.activate(UUID())
        #expect(saved.restore().selectedTab.activePane.selectionMode == .standard)
        saved.activate(space)
        let data = try JSONEncoder().encode(saved)
        let layout = try JSONDecoder().decode(SavedWindow.self, from: data).restore().selectedTab.layout
        #expect(layout.activePane.selectionMode == .standard)
        #expect(layout.left.selectionMode == .checkbox)
        #expect(layout.left.browser.selectedIDs == ["photo-2"])
        let first = try #require(layout.left.tabs.first)
        layout.left.selectTab(first.id)
        #expect(layout.left.browser.selectedIDs == ["notes"])
        #expect(layout.left.browser.focusedID == "report")
    }

    @Test func focusDoesNotEnterHistoryOrChangeTheScopeOfSelectionTools() {
        let browser = BrowserState()
        browser.selectionMode = .checkbox
        browser.setChecked(true, for: "notes")
        browser.setChecked(true, for: "report")
        browser.focusRow("photo-2")
        browser.setChecked(true, for: "missing")
        browser.useSelectionTool(.save)
        browser.useSelectionTool(.sameExtension)
        #expect(browser.selectedIDs == ["photo-2", "photo-10"])
        browser.useSelectionTool(.undo)
        #expect(browser.selectedIDs == ["notes", "report"])
        #expect(browser.focusedID == "photo-2")
        browser.useSelectionTool(.undo)
        #expect(browser.selectedIDs == ["notes"])
        browser.useSelectionTool(.restore)
        browser.toggleQuickFind()
        browser.updateFilter("10")
        #expect(browser.selectedIDs == ["notes", "report"])
        #expect(browser.focusedID == "photo-10")
        browser.updateFilter("")
        browser.toggleQuickFind()
        browser.updateFilter("Report")
        #expect(browser.selectedIDs == ["report"])
        #expect(browser.focusedID == nil)
        browser.updateFilter("")
        #expect(browser.focusedID == "photo-2")
        browser.setChecked(false, for: "report")
        #expect(browser.focusedID == "report")
        #expect(browser.selectedIDs == ["notes"])
        browser.selectionMode = .standard
        #expect(browser.focusedID == "notes")
    }

    @Test func previewAndNavigationKeepOnlyCurrentCheckedResources() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt", "C.txt", "D.txt"]) { browser, folder in
            let files = browser.visibleItems.filter { $0.kind == .file }
            browser.selectionMode = .checkbox
            for file in files.prefix(2) { browser.setChecked(true, for: file.id) }
            let checked = Set(files.prefix(2).map(\.id))
            browser.focusRow(files[2].id)
            let preview = try #require(LocalPreview(browser: browser))
            #expect(preview.url(in: browser) == folder.appending(path: "C.txt"))
            #expect(browser.selectedIDs == checked)
            preview.move(by: 1, in: browser)
            #expect(preview.url(in: browser) == folder.appending(path: "D.txt"))
            #expect(browser.selectedIDs == checked)
            preview.restore()
            #expect(browser.focusedID == files[2].id)
            #expect(browser.selectedIDs == checked)
            browser.useSelectionTool(.save)
            let item = try #require(browser.visibleItems.first { $0.kind == .directory })
            let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
            target.perform(.open)
            await browser.loadPending()
            #expect(browser.selectedItems.isEmpty && browser.focusedID == nil)
            #expect(!BrowserCommand.delete.isAvailable(in: CommandContext(browser: browser)))
            let original = folder.appending(path: "A.txt")
            try FileManager.default.moveItem(at: original, to: folder.deletingLastPathComponent().appending(path: "old"))
            try Data().write(to: original)
            try #require(browser.goBack())
            await browser.loadPending()
            browser.useSelectionTool(.restore)
            #expect(browser.selectedItems.map(\.name) == ["B.txt"])
            #expect(browser.focusedItem?.name == "C.txt")
            try FileManager.default.removeItem(at: folder.appending(path: "B.txt"))
            browser.retryLoad()
            await browser.loadPending()
            #expect(browser.selectedItems.isEmpty && browser.selectedIDs.isEmpty)
            #expect(!BrowserCommand.delete.isAvailable(in: CommandContext(browser: browser)))
            #expect(LocalPreview(browser: browser)?.url(in: browser) == folder.appending(path: "C.txt"))
        }
    }
}
