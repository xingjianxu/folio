import Testing
@testable import Folio

@MainActor
struct BrowserGalleryTests {
    @Test func horizontalStripPagesByWidthAndClampsAtTheLastResult() throws {
        let grid = try #require(BrowserGridLayout(kind: .gallery, size: .large, width: 180))
        #expect(grid.count == 1)
        let pitch = try #require(grid.cellWidth) + BrowserGridLayout.gap
        #expect(grid.visibleRows(offset: -8, viewport: pitch * 2, total: 0) == 0..<0)
        #expect(grid.visibleRows(offset: 127 * pitch + 3, viewport: pitch * 2, total: 160) == 127..<130)
        #expect(grid.visibleRows(offset: 158 * pitch, viewport: pitch * 3, total: 160) == 158..<160)
    }

    @Test(arguments: BrowserSelectionMode.allCases)
    func previewFollowsVisibleFocusAndNeverSubstitutesSameName(mode: BrowserSelectionMode) throws {
        let items = ["photo-2", "photo-10", "other"].map { BrowserItem(id: $0, name: "same.png", kind: .file) }
        let browser = BrowserState(items: items)
        browser.selectionMode = mode
        browser.select(["photo-2"], focus: "photo-2")
        browser.viewKind = .gallery
        let first = try #require(browser.galleryItem(in: items))
        #expect(SamplePreview.content(for: first) == .landscape(.sunrise))
        browser.selectGridItem(items[1], in: items, toggle: false, anchor: nil)
        let second = try #require(browser.galleryItem(in: items))
        #expect(SamplePreview.content(for: second) == .landscape(.dusk))
        #expect(browser.selectedIDs == (mode.separatesFocus ? ["photo-2"] : ["photo-10"]))
        #expect(browser.galleryItem(in: [items[0], items[2]]) == nil)
        browser.selectGridItem(items[2], in: items, toggle: false, anchor: nil)
        let last = try #require(browser.galleryItem(in: items))
        #expect(SamplePreview.content(for: last) == .unavailable)
    }
}
