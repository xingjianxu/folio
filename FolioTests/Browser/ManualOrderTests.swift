import Foundation
import Testing
@testable import Folio

struct ManualOrderTests {
    @Test func independentOrdersAcrossViewsPersistAcrossRestart() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-manual-order-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("a.jpg")
        let fileB = tempDir.appendingPathComponent("b.jpg")
        let fileC = tempDir.appendingPathComponent("c.jpg")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        try Data("c".utf8).write(to: fileC)

        let storeURL = tempDir.appendingPathComponent("manual-order.json")
        let items = [
            BrowserItem(id: "a", name: "a.jpg", kind: .file),
            BrowserItem(id: "b", name: "b.jpg", kind: .file),
            BrowserItem(id: "c", name: "c.jpg", kind: .file),
        ]

        let dirScope = ManualOrderScope.normalizedDirectory(
            instanceID: "local",
            sourceID: "disk",
            path: tempDir.path + "/"
        )
        let colAScope = ManualOrderScope.collection(id: "col-a")
        let colBScope = ManualOrderScope.collection(id: "col-b")

        do {
            let store = FileManualOrderStore(fileURL: storeURL)
            let dirBrowser = BrowserState(items: items, manualOrderStore: store, manualOrderScope: dirScope)
            let colABrowser = BrowserState(items: items, manualOrderStore: store, manualOrderScope: colAScope)
            let colBBrowser = BrowserState(items: items, manualOrderStore: store, manualOrderScope: colBScope)

            // Drag/reorder rows differently in each view.
            dirBrowser.moveItems(fromOffsets: IndexSet(integer: 2), toOffset: 0) // [c, a, b]
            dirBrowser.setPinned(true, for: "b") // pinned b stays on top -> [b, c, a]

            colABrowser.reorderItems(["b", "c", "a"])
            colABrowser.setPinned(true, for: "a") // [a, b, c]

            colBBrowser.reorderItems(["a", "c", "b"]) // no pins -> [a, c, b]

            #expect(dirBrowser.sortedItems.map(\.id) == ["b", "c", "a"])
            #expect(colABrowser.sortedItems.map(\.id) == ["a", "b", "c"])
            #expect(colBBrowser.sortedItems.map(\.id) == ["a", "c", "b"])
        }

        // Real files on disk must never be moved or altered by reordering rows.
        #expect(try Data(contentsOf: fileA) == Data("a".utf8))
        #expect(try Data(contentsOf: fileB) == Data("b".utf8))
        #expect(try Data(contentsOf: fileC) == Data("c".utf8))

        // Reopen store to simulate app restart.
        let reopened = FileManualOrderStore(fileURL: storeURL)
        let dirAfter = BrowserState(items: items, manualOrderStore: reopened, manualOrderScope: dirScope)
        let colAAfter = BrowserState(items: items, manualOrderStore: reopened, manualOrderScope: colAScope)
        let colBAfter = BrowserState(items: items, manualOrderStore: reopened, manualOrderScope: colBScope)

        #expect(dirAfter.manualOrderMode == .manual)
        #expect(dirAfter.sortedItems.map(\.id) == ["b", "c", "a"])
        #expect(dirAfter.isPinned("b"))
        #expect(dirAfter.manualOrder(for: "c") == 0)
        #expect(dirAfter.manualOrder(for: "a") == 1)

        #expect(colAAfter.sortedItems.map(\.id) == ["a", "b", "c"])
        #expect(colAAfter.isPinned("a"))
        #expect(!colAAfter.isPinned("b"))

        #expect(colBAfter.sortedItems.map(\.id) == ["a", "c", "b"])
        #expect(!colBAfter.hasPinnedItems)
    }

    @Test func removeEntryPreservesNeighborOrderAndRestoreAutoSortHandlesPins() {
        let store = InMemoryManualOrderStore()
        let scope = ManualOrderScope.collection(id: "album-1")
        let items = [
            BrowserItem(id: "1", name: "Photo 1.jpg", kind: .file),
            BrowserItem(id: "2", name: "Photo 2.jpg", kind: .file),
            BrowserItem(id: "10", name: "Photo 10.jpg", kind: .file),
        ]
        let browser = BrowserState(items: items, manualOrderStore: store, manualOrderScope: scope)

        // Default auto sort preserves natural order.
        #expect(browser.manualOrderMode == .auto)
        #expect(browser.sortedItems.map(\.id) == ["1", "2", "10"])

        browser.reorderItems(["10", "1", "2"])
        browser.setPinned(true, for: "2")
        #expect(browser.manualOrder(for: "10") == 0)
        #expect(browser.manualOrder(for: "1") == 1)
        #expect(browser.manualOrder(for: "2") == 2)

        // Removing middle entry "1" leaves neighbors' exact manualOrder values intact.
        browser.removeManualOrderEntry(for: "1")
        #expect(browser.manualOrder(for: "10") == 0)
        #expect(browser.manualOrder(for: "1") == nil)
        #expect(browser.manualOrder(for: "2") == 2)

        // Move within unpinned section works; moving across pinned boundary is ignored.
        #expect(browser.moveItem("2", by: 1) == false)
        #expect(browser.moveItem("10", by: -1) == false)

        // Restore auto sort preserving pins.
        browser.restoreAutomaticSort(clearPins: false)
        #expect(browser.manualOrderMode == .auto)
        #expect(browser.isPinned("2"))
        #expect(browser.manualOrder(for: "10") == nil)
        #expect(browser.sortedItems.map(\.id) == ["2", "1", "10"])

        // Reverse sort order keeps pinned items on top and reverses unpinned natural order.
        browser.reverseSortOrder()
        #expect(browser.sortedItems.map(\.id) == ["2", "10", "1"])

        // Restore auto sort clearing pins returns exact natural order.
        browser.restoreAutomaticSort(clearPins: true)
        #expect(!browser.hasPinnedItems)
        #expect(browser.sortedItems.map(\.id) == ["10", "2", "1"])
    }
}
