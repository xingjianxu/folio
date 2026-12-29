import Foundation
import Testing
@testable import Folio

@MainActor
struct LocalPreviewTests {
    @Test func previewStaysWithItsTabAtTheSamePath() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let pane = PaneState(browser: browser)
            let first = try #require(browser.item(at: 0))
            browser.select([first.id])
            let preview = try #require(LocalPreview(browser: browser))
            let other = pane.addTab().browser
            await other.loadPending()
            other.select([first.id])
            try #require(other.currentLocation == browser.currentLocation && other.canQuickLook)
            #expect(preview.url(in: other) == nil)
            preview.move(by: 1, in: other)
            #expect(other.focusedID == first.id)
            #expect(preview.url(in: browser) != nil)
        }
    }

    @Test func quickLookButtonPreviewsCheckedItemAndHonorsAvailability() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, root in
            #expect(!browser.canQuickLook)
            let first = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let second = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.selectionMode = .checkbox
            browser.select([first.id])
            browser.focusRow(second.id)
            #expect(browser.canQuickLook)
            browser.requestQuickLook()
            #expect(browser.quickLookRequest == first.id)
            #expect(browser.focusedID == second.id)
            let preview = try #require(LocalPreview(browser: browser, focus: browser.quickLookRequest))
            #expect(preview.url(in: browser) == root.appending(path: first.name))
            preview.restore()
            #expect(browser.focusedID == second.id)
            #expect(browser.selectedIDs == [first.id])
            browser.select([first.id, second.id], focus: second.id)
            browser.requestQuickLook()
            #expect(browser.quickLookRequest == second.id)
            browser.updateFilter("no-such-file")
            await browser.loadPending()
            #expect(!browser.canQuickLook)
            browser.requestQuickLook()
            #expect(browser.quickLookRequest == nil)
        }
    }

    @Test func arrowsAndListSelectionFollowLiveOrderThenRestoreMultipleItems() async throws {
        let names = ["A # 中文.txt", "B.txt", "C.txt"]
        try await LocalBrowserFixture.withBrowser(files: names) { browser, folder in
            #expect(LocalPreview(browser: browser) == nil)
            browser.reverseSortOrder()
            await browser.loadPending()
            browser.updateFilter("txt")
            await browser.loadPending()
            let files = browser.visibleItems
            try #require(files.map(\.name) == names.reversed())
            let ids: Set = [files[0].id, files[1].id]
            browser.select(ids, focus: files[1].id)
            let preview = try #require(LocalPreview(browser: browser))
            #expect(preview.url(in: browser) == folder.appending(path: names[1]))
            preview.move(by: 1, in: browser)
            preview.move(by: 1, in: browser)
            #expect(preview.url(in: browser) == folder.appending(path: names[0]))
            browser.select([files[0].id])
            #expect(preview.url(in: browser) == folder.appending(path: names[2]))
            preview.restore()
            #expect(browser.selectedIDs == ids)
            #expect(browser.focusedID == files[1].id)
            #expect(browser.filterQuery == "txt")
            browser.updateFilter("no-such-file")
            await browser.loadPending()
            #expect(preview.url(in: browser) == nil)
        }
    }

    @Test func restoresSelectedRowsAfterWindowEviction() async throws {
        let names = (0..<400).map { "File \($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, _ in
            let first = try #require(browser.item(at: 0))
            browser.select([first.id])
            let preview = try #require(LocalPreview(browser: browser))
            preview.move(by: 1, in: browser)
            browser.showRows(390..<400)
            await browser.prefetch()
            try #require(browser.item(at: 0) == nil)
            let last = try #require(browser.item(at: 399))
            browser.select([last.id])
            preview.restore()
            #expect(browser.selectedRows[0]?.id == first.id)
            #expect(browser.focusedID == first.id)
            #expect(browser.revealID == first.id)
        }
    }

    @Test func replacementDoesNotInheritPreviewOrSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, folder in
            let item = try #require(browser.visibleItems.first { $0.kind == .file })
            browser.select([item.id])
            BrowserNameCommand.rename.begin(in: browser)
            try #require(browser.nameEdit != nil)
            #expect(LocalPreview(browser: browser) == nil)
            browser.nameEdit = nil
            let preview = try #require(LocalPreview(browser: browser))
            let original = folder.appending(path: item.name)
            try FileManager.default.moveItem(at: original, to: folder.deletingLastPathComponent().appending(path: "old"))
            try Data().write(to: original)
            browser.retryLoad()
            await browser.loadPending()
            #expect(preview.url(in: browser) == nil)
            preview.restore()
            #expect(browser.selectedIDs.isEmpty)
            #expect(browser.focusedID == nil)
        }
    }
}
