import Testing
@testable import Folio

struct BrowserSummaryTests {
    @Test func countsKnownAndUnknownSizesSeparately() {
        let browser = BrowserState(items: [
            BrowserItem(id: "empty", name: "Empty", kind: .file, byteCount: 0),
            BrowserItem(id: "folder", name: "Album", kind: .directory),
            BrowserItem(id: "notes", name: "Notes", kind: .file, byteCount: 450)
        ])
        let all = BrowserSummary(browser: browser)
        #expect(all.visibleCount == 3)
        #expect(all.selectedCount == 0)
        #expect(all.knownBytes == 450)
        #expect(all.unknownCount == 1)
        browser.select(["empty", "folder"])
        let mixed = BrowserSummary(browser: browser)
        #expect(mixed.selectedCount == 2)
        #expect(mixed.knownBytes == 0)
        #expect(mixed.unknownCount == 1)
        browser.select(["folder"])
        let folder = BrowserSummary(browser: browser)
        #expect(folder.knownBytes == nil)
        #expect(folder.detail.contains("大小未知"))
        #expect(BrowserSummary(browser: BrowserState(items: [])).detail == "已选 0 项，共 0 项")
    }

    @Test func switchingDirectionRestoresTheSourcesOwnTotals() {
        let workspace = WorkspaceState()
        workspace.browser.select(["notes", "report"])
        workspace.layout.toggleSplit()
        workspace.browser.select(["photo-2"])
        let right = BrowserSummary(browser: workspace.browser)
        #expect(right.selectedCount == 1)
        #expect(right.knownBytes == 1_260_000)
        workspace.layout.swapDirection()
        let left = BrowserSummary(browser: workspace.browser)
        #expect(left.selectedCount == 2)
        #expect(left.knownBytes == 87_000)
    }
}
