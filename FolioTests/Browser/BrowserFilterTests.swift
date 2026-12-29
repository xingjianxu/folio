import Foundation
import Testing
@testable import Folio

struct BrowserFilterTests {
    @Test func hiddenRowsAreExcludedUntilCleared() {
        let browser = BrowserState()
        browser.select(["notes", "photo-2"], focus: "notes")
        browser.updateFilter("PhO")
        #expect(browser.visibleItems.map(\.id) == ["photo-2", "photo-10"])
        #expect(browser.selectedIDs == ["photo-2"])
        browser.select(Set(browser.sortedItems.map(\.id)))
        #expect(browser.selectedItems.map(\.id) == ["photo-2", "photo-10"])
        browser.updateFilter("xyz")
        #expect(browser.visibleItems.isEmpty)
        #expect(browser.selectedIDs.isEmpty)
        #expect(browser.focusedID == nil)
        browser.updateFilter("")
        #expect(browser.selectedIDs == ["notes", "photo-2"])
        #expect(browser.focusedID == "notes")
    }

    @Test func quickFindUsesSortOrderAndLocationTabsAreIndependent() {
        let pane = PaneState()
        let first = pane.selectedTab
        first.browser.reverseSortOrder()
        first.browser.toggleQuickFind()
        first.browser.updateFilter("pho")
        #expect(first.browser.focusedID == "photo-10")
        #expect(first.browser.matchCount == 2)
        #expect(first.browser.visibleItems.count == 4)
        let next = pane.addTab()
        #expect(next.browser.filterQuery.isEmpty)
        #expect(!next.browser.isQuickFind)
        pane.selectTab(first.id)
        #expect(pane.browser.filterQuery == "pho")
        #expect(!pane.browser.navigate(to: SampleDirectorySource.unreadable))
        #expect(pane.browser.filterQuery == "pho")
        #expect(pane.browser.navigate(to: SampleDirectorySource.projects))
        #expect(pane.browser.filterQuery.isEmpty)
    }

    #if os(macOS)
    @MainActor @Test func onlyCommittedInputAffectsFilter() {
        let input = BrowserFilterInput()
        let browser = BrowserState()
        input.commit = { browser.updateFilter($0) }
        let replacement = NSRange(location: NSNotFound, length: 0)
        input.setMarkedText("hua", selectedRange: NSRange(location: 3, length: 0), replacementRange: replacement)
        #expect(input.hasMarkedText())
        #expect(browser.filterQuery.isEmpty)
        input.insertText("画", replacementRange: replacement)
        #expect(browser.filterQuery == "画")
        #expect(!input.hasMarkedText())
    }
    #endif

    @Test func visibilityPreservesSampleDataAndPrunesHiddenSelections() {
        let browser = BrowserState(items: [
            BrowserItem(id: "visible", name: "Photo.jpg", kind: .file),
            BrowserItem(id: "hidden", name: ".Photo.jpg", kind: .file),
            BrowserItem(id: "folder", name: ".Cache", kind: .directory)
        ])
        #expect(browser.visibleItems.map(\.id) == ["visible"])
        #expect(BrowserSummary(browser: browser).hiddenCount == 2)
        browser.updateFilter("jpg")
        #expect(browser.hiddenCount == 1)
        browser.toggleHiddenItems()
        #expect(browser.visibleItems.count == 2)
        browser.select(["visible", "hidden"], focus: "hidden")
        browser.toggleHiddenItems()
        #expect(browser.selectedItems.map(\.id) == ["visible"])
        #expect(browser.focusedID == "visible")
        browser.toggleQuickFind()
        browser.updateFilter("cache")
        #expect(browser.hiddenCount == 2)
        #expect(browser.focusedID == nil)
        browser.toggleHiddenItems()
        #expect(browser.focusedID == "folder")
        #expect(browser.directory?.items.count == 3)
    }
}
