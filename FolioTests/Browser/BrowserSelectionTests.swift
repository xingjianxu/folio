import Testing
@testable import Folio

struct BrowserSelectionTests {
    @Test func panesAndLocationTabsRetainIndependentSelections() throws {
        let layout = PaneLayout()
        let left = layout.left
        left.browser.select(["notes"])
        layout.toggleSplit()
        let right = try #require(layout.right)
        right.browser.select(["photo-10", "report"], focus: "photo-10")
        let tab = right.selectedTab
        let second = right.addTab()
        #expect(second.selectedIDs.isEmpty)
        second.selectedIDs = ["photo-2"]
        right.selectTab(tab.id)

        #expect(right.browser.focusedID == "photo-10")
        #expect(right.browser.selectedItems.map(\.id) == ["photo-10", "report"])
        #expect(left.selectedTab.selectedIDs == ["notes"])
        #expect(left.browser.focusedID == "notes")
    }

    @Test func visibleOrderAndLeadFollowIDsAcrossReordering() {
        let browser = BrowserState()
        browser.select(["report"])
        browser.reverseSortOrder()
        browser.select(["photo-2", "photo-10", "report"])
        #expect(browser.focusedID == "photo-2")
        #expect(browser.selectedItems.map(\.id) == ["report", "photo-10", "photo-2"])
        browser.reverseSortOrder()
        #expect(browser.focusedID == "photo-2")
        #expect(browser.selectedItems.map(\.id) == ["photo-2", "photo-10", "report"])
    }

    @Test func reloadDropsMissingIDsAndNeverSelectsAReplacementWithTheSameName() {
        let source = MutableDirectory()
        let root = SampleDirectorySource.root
        let browser = BrowserState(source: source, initialLocation: root)
        browser.select(["notes", "report", "invalid"], focus: "notes")
        #expect(browser.selectedIDs == ["notes", "report"])
        source.items[0] = BrowserItem(id: "replacement", name: "Notes.md", kind: .file)
        #expect(browser.navigate(to: root))
        #expect(browser.selectedIDs == ["report"])
        #expect(browser.focusedID == "report")
        source.items = []
        #expect(browser.navigate(to: root))
        #expect(browser.selectedIDs.isEmpty)
        #expect(browser.focusedID == nil)
    }

    @Test func navigationRestoresSelectionAndFailedLoadsLeaveItIntact() {
        let browser = BrowserState()
        browser.select(["notes"])
        #expect(browser.navigate(to: SampleDirectorySource.projects))
        #expect(browser.selectedIDs.isEmpty)
        browser.select(["project-notes"])
        #expect(!browser.navigate(to: SampleDirectorySource.unreadable))
        #expect(browser.selectedIDs == ["project-notes"])
        #expect(browser.goBack())
        #expect(browser.selectedIDs == ["notes"])
        #expect(browser.goForward())
        #expect(browser.focusedID == "project-notes")
    }

    private final class MutableDirectory: BrowserDirectorySource {
        var items = SampleDirectorySource.rootItems
        func directory(at location: BrowserLocation) throws -> BrowserDirectory {
            BrowserDirectory(location: location, name: "测试", items: items)
        }
    }
}
