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

    private func makeBrowser(names: [String]) -> BrowserState {
        BrowserState(items: names.enumerated().map {
            BrowserItem(id: String($0.offset), name: $0.element, kind: .file)
        })
    }
}
