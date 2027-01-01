#if os(macOS)
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct DoubleClickTests {
    private func table(_ browser: BrowserState, groups: [GroupedBrowserRow]? = nil,
                       outline: BrowserOutlineState.Rows? = nil) -> NativeFileTable {
        NativeFileTable(browser: browser, viewport: BrowserViewport(), listing: browser.listing,
                        items: browser.visibleItems, groups: groups, outline: outline, label: "Test",
                        metrics: .init(rowHeight: 28, spacing: 0)) { _ in AnyView(EmptyView()) }
    }

    @Test func blankHeaderAndUnloadedRowsHaveNoClickTarget() throws {
        let browser = BrowserState(items: [BrowserItem(id: "a", name: "A.txt", kind: .file)])
        browser.setSingleGroup(.kind)
        let rows = browser.groupedSnapshot(for: browser.visibleItems).visibleRows(collapsedPaths: [])
        let grouped = table(browser, groups: rows)
        #expect(grouped.item(at: -1) == nil)
        #expect(grouped.item(at: 0) == nil)
        #expect(grouped.item(at: 1)?.id == "a")
        #expect(grouped.item(at: rows.count) == nil)
        let loading = table(browser, outline: .init(count: 1))
        #expect(loading.item(at: 0) == nil)
    }

    @Test func doubleClickUsesOnlyTheClickedItemEvenIfSelectionChangesBeforeLaunch() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, root in
            let list = table(browser)
            let row = try #require(browser.visibleItems.firstIndex { $0.name == "A.txt" })
            let file = try #require(list.item(at: row))
            let other = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)
            browser.select([file.id, other.id])
            let task = try #require(opener.activate(file, in: browser, from: list.listing.location))
            browser.select([other.id])
            await task.value
            #expect(handler.calls.map { $0.0 } == [root.appending(path: file.name)])
            #expect(browser.selectedIDs == [other.id])
            #expect(browser.openFailures == nil)
        }
    }

    @Test func applicationDoubleClickSurvivesRefreshAndFocusChange() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Checked.txt"]) { browser, root in
            let bundle = root.appending(path: "Tool.app", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            let list = table(browser)
            let row = try #require(browser.visibleItems.firstIndex { $0.kind == .application })
            let app = try #require(list.item(at: row))
            let checked = try #require(browser.visibleItems.first { $0.name == "Checked.txt" })
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)
            browser.selectionMode = .checkbox
            browser.setChecked(true, for: checked.id)
            browser.retryLoad()
            let task = try #require(opener.activate(app, in: browser, from: list.listing.location))
            browser.focusRow(checked.id)
            await task.value
            #expect(handler.calls.map { $0.0 } == [bundle])
            #expect(browser.selectedIDs == [checked.id])
            #expect(browser.focusedID == checked.id)
            #expect(browser.openFailures == nil)
        }
    }

    @Test func gridDoubleClickDuringRefreshOpensOnlyTheClickedArchiveInternally() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Archive.zip", "Other.txt"]) { browser, _ in
            browser.viewKind = .grid
            let archive = try #require(browser.visibleItems.first { $0.name == "Archive.zip" })
            let other = try #require(browser.visibleItems.first { $0.name == "Other.txt" })
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)
            browser.retryLoad()
            let task = try #require(opener.activate(archive, in: browser, from: browser.currentLocation))
            browser.focusRow(other.id)
            await task.value
            #expect(browser.archive?.file.id == archive.resource?.id)
            #expect(handler.calls.isEmpty)
            #expect(browser.openFailures == nil)
        }
    }

    @Test func doubleClickOpensCurrentRowAfterRefresh() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let original = try #require(table(browser).item(at: 0))
            browser.select([original.id])
            try FileManager.default.createDirectory(at: root.appending(path: "A"), withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            let display = table(browser)
            let current = try #require(display.item(at: 0))
            try #require(current.name == "A" && current.id != original.id)
            BrowserOpen.shared.activate(current, in: browser, from: display.listing.location)
            await browser.loadPending()
            #expect(browser.currentLocation == current.destination)
        }
    }

    @Test func doubleClickUsesClickedRowWhenSelectionHasNotSynced() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Other.txt"]) { browser, _ in
            let list = table(browser)
            let row = try #require(browser.visibleItems.firstIndex { $0.kind == .directory })
            let folder = try #require(list.item(at: row))
            browser.retryLoad()
            await browser.loadPending()
            list.select([row])
            try #require(browser.selectedIDs.isEmpty)
            BrowserOpen.shared.activate(folder, in: browser, from: list.listing.location)
            #expect(browser.selectedIDs == [folder.id])
            await browser.loadPending()
            #expect(browser.currentLocation == folder.destination)
        }
    }

    @Test func openingStaleDisplayedItemRejectsReplacementOrRename() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let list = table(browser)
            let folder = try #require(list.item(at: 0))
            list.select([0])
            let original = root.appending(path: folder.name)
            try FileManager.default.moveItem(at: original, to: root.appending(path: "Moved"))
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            BrowserOpen.shared.activate(folder, in: browser, from: list.listing.location)
            #expect(browser.requestID == nil)
            #expect(browser.currentLocation == list.listing.location)
        }
    }

    @Test func directoryReadRejectsReplacementBeforeParentRefresh() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let list = table(browser)
            let folder = try #require(list.item(at: 0))
            let original = root.appending(path: folder.name)
            try FileManager.default.moveItem(at: original, to: root.appending(path: "Moved"))
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)

            BrowserOpen.shared.activate(folder, in: browser, from: list.listing.location)
            await browser.loadPending()
            #expect(browser.currentLocation == list.listing.location)
            #expect(browser.failedLocation == folder.destination)
            #expect(browser.errorMessage == DirectoryFailure(.stale).localizedDescription)
        }
    }

    @Test func gridActivationRejectsOldAddressAndPendingNavigation() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, root in
            browser.viewKind = .grid
            let location = try #require(browser.currentLocation)
            let file = try #require(browser.visibleItems.first { $0.kind == .file })
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)
            try FileManager.default.moveItem(at: root.appending(path: file.name), to: root.appending(path: "B.txt"))
            browser.retryLoad()
            await browser.loadPending()
            let renamed = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.focusRow(folder.id)
            #expect(opener.activate(file, in: browser, from: location) == nil)
            #expect(browser.focusedID == folder.id)

            let task = try #require(opener.activate(renamed, in: browser, from: location))
            browser.navigate(to: try #require(folder.destination))
            await task.value
            #expect(handler.calls.isEmpty)
            await browser.loadPending()
            #expect(browser.currentLocation == folder.destination)
            #expect(browser.openFailures == nil)
        }
    }
}
#endif
