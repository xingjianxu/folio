import Testing
@testable import Folio

struct BrowserStateTests {
    @Test func sortsFileNamesInNaturalOrder() {
        let browser = makeBrowser(names: ["Photo 10.jpg", "Photo 2.jpg", "Photo 1.jpg"])
        #expect(browser.sortedItems.map(\.name) == ["Photo 1.jpg", "Photo 2.jpg", "Photo 10.jpg"])

        browser.reverseSortOrder()
        #expect(browser.sortedItems.map(\.name) == ["Photo 10.jpg", "Photo 2.jpg", "Photo 1.jpg"])
    }

    @Test func sortingIsIndependentForEachWindow() {
        let first = makeBrowser(names: ["A", "B"])
        let second = makeBrowser(names: ["A", "B"])

        first.reverseSortOrder()
        #expect(first.sortedItems.map(\.name) == ["B", "A"])
        #expect(second.sortedItems.map(\.name) == ["A", "B"])
    }

    @Test func equalNamesRetainSeparateStableIdentities() {
        let browser = BrowserState(items: [
            BrowserItem(id: "second", name: "Notes.md", kind: .file),
            BrowserItem(id: "first", name: "Notes.md", kind: .file)
        ])

        #expect(browser.sortedItems.map(\.id) == ["first", "second"])
        browser.reverseSortOrder()
        #expect(browser.sortedItems.map(\.id) == ["first", "second"])
    }

    @Test func sortedItemsCachesAcrossSelectionAndFocusChangesAndInvalidatesOnSpecOrDirectoryChange() {
        let items = (0..<10_000).map { i in
            BrowserItem(id: String(format: "id-%05d", i), name: "Photo \((9_999 - i) % 1000).jpg", kind: .file)
        }
        let browser = BrowserState(items: items)
        let first = browser.sortedItems
        #expect(first.count == 10_000)
        #expect(browser.sortedItemsComputeCount == 1)

        // Repeated reads, selection, focus, and selectionMode changes reuse cache.
        #expect(browser.sortedItems.count == 10_000)
        #expect(browser.visibleItems.count == 10_000)
        browser.select([first[0].id, first[1].id])
        browser.focusRow(first[2].id)
        browser.selectionMode = .checkbox
        browser.focusRow(first[3].id)
        browser.selectionMode = .standard
        #expect(browser.sortedItemsComputeCount == 1)

        // Sort spec changes invalidate and recompute.
        browser.reverseSortOrder()
        let reversed = browser.sortedItems
        #expect(browser.sortedItemsComputeCount == 2)
        #expect(reversed.first?.name == first.last?.name)

        browser.setPrimarySort(.name(), direction: .asc)
        #expect(browser.sortedItems.first?.name == "Photo 0.jpg")
        #expect(browser.sortedItemsComputeCount == 3)

        // Hidden toggle, tag filter, viewKind, and navigation invalidate cleanly.
        browser.toggleHiddenItems()
        #expect(browser.sortedItems.count == 10_000)
        #expect(browser.sortedItemsComputeCount == 4)

        browser.applyTagFilter(Set([first[0].id]))
        #expect(browser.sortedItems.count == 1)
        #expect(browser.sortedItemsComputeCount == 5)
        browser.applyTagFilter(nil)
        #expect(browser.sortedItems.count == 10_000)
        #expect(browser.sortedItemsComputeCount == 6)

        browser.viewKind = .grid
        _ = browser.sortedItems
        #expect(browser.sortedItemsComputeCount == 7)

        browser.navigate(to: SampleDirectorySource.empty)
        #expect(browser.sortedItems.isEmpty)
        #expect(browser.sortedItemsComputeCount == 8)
    }

    private func makeBrowser(names: [String]) -> BrowserState {
        BrowserState(items: names.enumerated().map {
            BrowserItem(id: String($0.offset), name: $0.element, kind: .file)
        })
    }
}
