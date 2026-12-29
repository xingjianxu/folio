import Foundation
import Testing
@testable import Folio

@MainActor
struct SelectionToolTests {
    @Test func extensionInversionAndHistoryFollowIDsAndFocus() throws {
        let source = Directory()
        let browser = BrowserState(source: source, initialLocation: SampleDirectorySource.root)
        let context = CommandContext(browser: browser)
        func run(_ tool: SelectionTool) {
            let command = BrowserCommand.selection(tool)
            #expect(command.isAvailable(in: context))
            command.perform(in: context)
        }
        #expect(!SelectionTool.sameExtension.isAvailable(in: browser))
        browser.select(["a"])
        try #require(CommandResult.search(">扩展名", in: context).first).perform(in: browser)
        #expect(browser.selectedIDs == ["a", "b"])
        #expect(browser.focusedID == "a")
        run(.save)
        run(.invert)
        #expect(browser.selectedIDs == ["c", "folder"])
        browser.reverseSortOrder()
        run(.undo)
        #expect(browser.selectedItems.map(\.id) == ["b", "a"])
        #expect(browser.focusedID == "a")
        run(.redo)
        #expect(browser.selectedIDs == ["c", "folder"])
        source.items[1] = BrowserItem(id: "replacement", name: "B.JPG", kind: .file)
        #expect(browser.navigate(to: SampleDirectorySource.root))
        run(.undo)
        #expect(browser.selectedIDs == ["a"])
        browser.select(["c"])
        #expect(!SelectionTool.redo.isAvailable(in: browser))
        run(.restore)
        #expect(browser.selectedIDs == ["a"])
        browser.updateFilter("B.")
        run(.restore)
        #expect(browser.selectedIDs.isEmpty)
        run(.invert)
        #expect(browser.selectedIDs == ["replacement"])
        run(.undo)
        #expect(browser.selectedIDs.isEmpty)
        browser.updateFilter("")
        #expect(browser.selectedIDs == ["a"])
    }

    @Test func liveWildcardAndRegexUseDirectoryMatchesAcrossPagesWithoutSelectingRetainedFolders() async throws {
        let names = (0..<270).map { "A\($0).jpg" }
        try await LocalBrowserFixture.withBrowser(files: names + ["B.jpg", "C.txt"]) { browser, _ in
            browser.filterOptions = BrowserFilterOptions(syntax: .wildcard, filterFolders: false)
            browser.updateFilter("A*.jpg")
            await browser.loadPending()
            #expect(browser.directory?.window?.total == names.count + 1)
            browser.useSelectionTool(.matches)
            await browser.prefetch()
            #expect(Set(browser.selectedItems.map(\.name)) == Set(names))
            browser.useSelectionTool(.save)
            browser.filterOptions.syntax = .regex
            browser.updateFilter("^A1[0-9]\\.jpg$")
            await browser.loadPending()
            browser.select([])
            browser.useSelectionTool(.restore)
            #expect(Set(browser.selectedItems.map(\.name)) == Set(names[10..<20]))
            browser.toggleQuickFind()
            await browser.loadPending()
            browser.useSelectionTool(.matches)
            await browser.prefetch()
            #expect(Set(browser.selectedItems.map(\.name)) == Set(names[10..<20]))
            browser.updateFilter("")
            await browser.loadPending()
            #expect(browser.selectedIDs.isEmpty)
            browser.useSelectionTool(.restore)
            await browser.prefetch()
            #expect(Set(browser.selectedItems.map(\.name)) == Set(names))
        }
    }

    @Test func attributesUseCurrentFocusAndIgnoreMissingValues() {
        let source = Directory()
        let browser = BrowserState(source: source, initialLocation: SampleDirectorySource.root)
        for (tool, ids) in [
            (SelectionTool.sameSize, Set(["a", "b"])),
            (.sameDay, ["a", "c"]), (.sameName, ["a", "c"]),
            (.sameKind, ["a", "b", "c"]), (.sameExtension, ["a", "b"])
        ] {
            browser.select(["a", "folder"], focus: "a")
            browser.useSelectionTool(tool)
            #expect(browser.selectedIDs == ids)
            #expect(browser.focusedID == "a")
        }
        browser.select(["folder"])
        for tool in [SelectionTool.sameSize, .sameDay, .sameName, .sameExtension] {
            #expect(!tool.isAvailable(in: browser))
        }
        browser.toggleHiddenItems()
        browser.select(["hidden"])
        browser.useSelectionTool(.sameVisibility)
        #expect(browser.selectedIDs == ["hidden"])
        browser.useSelectionTool(.save)
        browser.toggleHiddenItems()
        browser.useSelectionTool(.restore)
        #expect(browser.selectedIDs.isEmpty)
    }

    @Test func historyIsScopedToDirectoryAndDoesNotRecordTemporarySelections() {
        let browser = BrowserState()
        browser.select(["notes"])
        browser.useSelectionTool(.save)
        browser.useSelectionTool(.invert)
        let restore = browser.selectionRestorer()
        browser.select(["report"])
        restore()
        #expect(browser.navigate(to: SampleDirectorySource.projects))
        #expect(!SelectionTool.undo.isAvailable(in: browser))
        #expect(!SelectionTool.restore.isAvailable(in: browser))
        #expect(browser.goBack())
        browser.useSelectionTool(.undo)
        #expect(browser.selectedIDs == ["notes"])
        #expect(SelectionTool.redo.isAvailable(in: browser))
        browser.select(["notes"])
        #expect(SelectionTool.redo.isAvailable(in: browser))
        browser.useSelectionTool(.redo)
        #expect(browser.selectedIDs == ["report", "photo-10", "photo-2"])
    }

    private final class Directory: BrowserDirectorySource {
        var items = [
            BrowserItem(id: "a", name: "A.jpg", kind: .file, byteCount: 0, modifiedAt: .distantPast),
            BrowserItem(id: "b", name: "B.JPG", kind: .file, byteCount: 0),
            BrowserItem(id: "c", name: "A.csv", kind: .file, modifiedAt: .distantPast),
            BrowserItem(id: "folder", name: "Album.jpg", kind: .directory),
            BrowserItem(id: "hidden", name: ".X.jpg", kind: .file)
        ]

        func directory(at location: BrowserLocation) throws -> BrowserDirectory {
            BrowserDirectory(location: location, name: "Fixture", items: items)
        }
    }
}
