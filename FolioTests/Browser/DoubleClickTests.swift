#if os(macOS)
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct DoubleClickTests {
    private func table(_ browser: BrowserState) -> NativeFileTable {
        NativeFileTable(browser: browser, viewport: BrowserViewport(), listing: browser.listing,
                        items: browser.visibleItems, groups: nil, outline: nil, label: "Test",
                        metrics: .init(rowHeight: 28, spacing: 0)) { _ in AnyView(EmptyView()) }
    }

    private func outline(_ browser: BrowserState) -> BrowserOutline {
        let outline = BrowserOutline()
        outline.configure()
        outline.update(table(browser))
        return outline
    }

    private func outline(in view: NSView) -> BrowserOutline? {
        (view as? BrowserOutline) ?? view.subviews.lazy.compactMap { self.outline(in: $0) }.first
    }

    @Test func rapidDoubleClicksAtSamePointEnterSuccessiveFolders() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            try FileManager.default.createDirectory(at: root.appending(path: "subfolder/Inner/Third"),
                                                    withIntermediateDirectories: true)
            let frame = NSRect(x: 0, y: 0, width: 640, height: 380)
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let list = try #require(outline(in: host))
            let point = list.convert(NSPoint(x: 100, y: list.rect(ofRow: 0).midY), to: nil)
            try #require(list.containsFilePoint(point))
            // An offscreen window receives the real local mouse monitor, but
            // does not track clicks. Supply the native doubleAction after each pair.
            @MainActor func click(_ count: Int) throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1
                    ))
                    NSApp.sendEvent(event)
                }
            }
            for (index, name) in ["subfolder", "Inner", "Third"].enumerated() {
                let folder = try #require(list.source?.item(at: 0))
                try #require(folder.name == name)
                let count = 2 * index + 1
                try click(count)
                #expect(browser.requestID == nil)
                try click(count + 1)
                list.finishDoubleClick(at: 0, clickCount: count + 1)
                try #require(browser.requestID != nil, "No navigation to \(name)")
                await browser.loadPending()
                try #require(browser.currentLocation == folder.destination)
                host.rootView = BrowserFileList(browser: browser, items: browser.visibleItems)
                host.layoutSubtreeIfNeeded()
            }
        }
    }

    @Test func continuedClicksNeverOpenAnotherFileOrReuseAnEarlierPress() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["B.txt"]) { browser, root in
            let list = outline(browser)
            let row = try #require(browser.visibleItems.firstIndex { $0.name == "B.txt" })
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)

            list.prepareClick(at: row, clickCount: 3)
            try Data().write(to: root.appending(path: "A.txt"))
            browser.retryLoad()
            await browser.loadPending()
            list.update(table(browser))
            try #require(list.source?.item(at: row)?.name == "A.txt")
            await list.finishDoubleClick(at: row, clickCount: 4, using: opener)?.value
            #expect(handler.calls.isEmpty)

            // A missed pair must consume the old press, even on the same file.
            list.prepareClick(at: row, clickCount: 5)
            await list.finishDoubleClick(at: row, clickCount: 8, using: opener)?.value
            await list.finishDoubleClick(at: row, clickCount: 6, using: opener)?.value
            #expect(handler.calls.isEmpty)

            list.prepareClick(at: row, clickCount: 9)
            await list.finishDoubleClick(at: row, clickCount: 10, using: opener)?.value
            #expect(handler.calls.map { $0.0 } == [root.appending(path: "A.txt")])
        }
    }

    @Test func missingFirstClickCannotOpenEvenASelectedRow() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, _ in
            let row = try #require(browser.visibleItems.firstIndex { $0.kind == .file })
            let folder = try #require(browser.visibleItems.firstIndex { $0.kind == .directory })
            browser.select([browser.visibleItems[row].id])
            let list = outline(browser)
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)
            await list.finishDoubleClick(at: row, using: opener)?.value
            #expect(handler.calls.isEmpty)
            list.prepareClick(at: -1)
            list.finishDoubleClick(at: folder, using: opener)
            #expect(browser.requestID == nil)
        }
    }

    @Test func firstClickIsConsumedEvenWhenSecondRowDoesNotMatch() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, root in
            let first = try #require(browser.visibleItems.firstIndex { $0.name == "A.txt" })
            let second = try #require(browser.visibleItems.firstIndex { $0.name == "B.txt" })
            let list = outline(browser)
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)
            list.prepareClick(at: first)
            await list.finishDoubleClick(at: second, using: opener)?.value
            await list.finishDoubleClick(at: first, using: opener)?.value
            #expect(handler.calls.isEmpty)
            list.prepareClick(at: second)
            await list.finishDoubleClick(at: second, using: opener)?.value
            await list.finishDoubleClick(at: second, using: opener)?.value
            #expect(handler.calls.map { $0.0 } == [root.appending(path: "B.txt")])
        }
    }

    @Test func leavingAndReturningToDirectoryInvalidatesFirstClick() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, _ in
            let file = try #require(browser.visibleItems.firstIndex { $0.kind == .file })
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            let list = outline(browser)
            list.prepareClick(at: file)
            browser.navigate(to: try #require(folder.destination))
            await browser.loadPending()
            try #require(browser.currentLocation == folder.destination)
            list.update(table(browser))
            try #require(browser.goBack())
            await browser.loadPending()
            list.update(table(browser))
            let handler = BrowserOpenTests.Handler()
            await list.finishDoubleClick(at: file, using: BrowserOpen(handler: handler))?.value
            #expect(handler.calls.isEmpty)
        }
    }

    @Test func switchingSameLocationTabsInvalidatesFirstClick() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, root in
            let otherTab = BrowserState(columnOf: browser)
            try #require(otherTab.currentLocation == browser.currentLocation)
            let file = try #require(browser.visibleItems.firstIndex { $0.name == "A.txt" })
            let list = outline(browser)
            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)

            list.prepareClick(at: file)
            list.update(table(otherTab))
            await list.finishDoubleClick(at: file, using: opener)?.value
            list.update(table(browser))
            await list.finishDoubleClick(at: file, using: opener)?.value
            #expect(handler.calls.isEmpty)

            list.prepareClick(at: file)
            await list.finishDoubleClick(at: file, using: opener)?.value
            #expect(handler.calls.map { $0.0 } == [root.appending(path: "A.txt")])
        }
    }

    @Test func movingTableBetweenWindowsInvalidatesFirstClick() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, root in
            let file = try #require(browser.visibleItems.firstIndex { $0.name == "A.txt" })
            let frame = NSRect(x: 0, y: 0, width: 480, height: 320)
            let oldWindow = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            let newWindow = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
            oldWindow.contentView = host
            defer {
                oldWindow.contentView = nil
                newWindow.contentView = nil
            }
            host.layoutSubtreeIfNeeded()
            let list = try #require(outline(in: host))

            let handler = BrowserOpenTests.Handler()
            let opener = BrowserOpen(handler: handler)
            list.prepareClick(at: file)
            oldWindow.contentView = nil
            newWindow.contentView = host
            try #require(list.window === newWindow)
            await list.finishDoubleClick(at: file, using: opener)?.value
            #expect(handler.calls.isEmpty)

            list.prepareClick(at: file)
            await list.finishDoubleClick(at: file, using: opener)?.value
            #expect(handler.calls.map { $0.0 } == [root.appending(path: "A.txt")])
        }
    }

    @Test func sameDirectoryRefreshKeepsFirstItemEvenWhenItsRowMoves() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["B.txt"]) { browser, root in
            let list = outline(browser)
            let row = try #require(browser.visibleItems.firstIndex { $0.name == "B.txt" })
            let file = browser.visibleItems[row]
            list.prepareClick(at: row)
            try Data().write(to: root.appending(path: "A.txt"))
            browser.retryLoad()
            await browser.loadPending()
            list.update(table(browser))
            let moved = try #require(browser.visibleItems.firstIndex { $0.id == file.id })
            try #require(moved != row)
            let handler = BrowserOpenTests.Handler()
            await list.finishDoubleClick(at: moved, using: BrowserOpen(handler: handler))?.value
            #expect(handler.calls.map { $0.0 } == [root.appending(path: file.name)])
        }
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
            let task = try #require(list.open(at: row, firstClick: file, using: opener))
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
            let task = try #require(list.open(at: row, firstClick: app, using: opener))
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

    @Test func doubleClickSurvivesRefreshBetweenClicks() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let list = table(browser)
            let folder = try #require(list.item(at: 0))
            list.select([0])
            try #require(browser.selectedIDs == [folder.id])

            // The localFiles has inserted a row above the folder. AppKit still shows the old list.
            try FileManager.default.createDirectory(at: root.appending(path: "A"), withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            try #require(browser.item(at: 0)?.id != folder.id)
            table(browser).open(at: 0, firstClick: folder)
            #expect(browser.requestID == nil)
            list.open(at: 0, firstClick: folder)
            await browser.loadPending()
            #expect(browser.currentLocation == folder.destination)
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
            list.open(at: row, firstClick: folder)
            #expect(browser.selectedIDs == [folder.id])
            await browser.loadPending()
            #expect(browser.currentLocation == folder.destination)
        }
    }

    @Test func doubleClickDoesNotFollowReplacementOrRename() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let list = table(browser)
            let folder = try #require(list.item(at: 0))
            list.select([0])
            let original = root.appending(path: folder.name)
            try FileManager.default.moveItem(at: original, to: root.appending(path: "Moved"))
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            list.open(at: 0, firstClick: folder)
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

            list.open(at: 0, firstClick: folder)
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
