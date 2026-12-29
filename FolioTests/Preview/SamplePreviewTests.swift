import Testing
@testable import Folio

struct SamplePreviewTests {
    @MainActor
    @Test func inspectorPreviewsOnlyCheckedSampleWithoutMovingFocus() throws {
        let browser = BrowserState()
        browser.selectionMode = .professional
        browser.select(["notes"])
        browser.focusRow("photo-2")
        browser.requestQuickLook()
        let preview = try #require(SamplePreview(browser: browser, focus: browser.quickLookRequest))
        #expect(preview.item.id == "notes")
        #expect(browser.focusedID == "photo-2")
        #expect(browser.selectedIDs == ["notes"])
    }

    @Test func requiresSelectionAndPreservesLeadAcrossRepeatedMoves() throws {
        let browser = BrowserState()
        #expect(SamplePreview(browser: browser) == nil)
        browser.select(["notes", "photo-10"], focus: "photo-10")
        var preview = try #require(SamplePreview(browser: browser))
        #expect(preview.content == .landscape(.dusk))
        for _ in 0..<50 {
            preview.move(by: 1)
            #expect(preview.item.id == "report")
            #expect(preview.content == .unavailable)
            preview.move(by: 1)
            #expect(preview.item.id == "report")
            preview.move(by: -1)
            #expect(preview.content == .landscape(.dusk))
        }
        #expect(browser.selectedIDs == ["notes", "photo-10"])
        #expect(browser.focusedID == "photo-10")
    }

    @Test func usesFilteredOrderAndDistinguishesNamesakes() throws {
        let namesake = BrowserItem(id: "another-photo", name: "Photo 2.jpg", kind: .file)
        let browser = BrowserState(items: SampleDirectorySource.rootItems + [namesake])
        browser.reverseSortOrder()
        browser.updateFilter("pho")
        browser.select(["another-photo"])
        var preview = try #require(SamplePreview(browser: browser))
        #expect(preview.items.map(\.id) == ["photo-10", "another-photo", "photo-2"])
        #expect(preview.content == .unavailable)
        preview.move(by: 1)
        #expect(preview.content == .landscape(.sunrise))
        #expect(browser.filterQuery == "pho")
    }

    @Test func albumIncludesTravelPhoto() throws {
        let browser = BrowserState()
        browser.navigate(to: SampleDirectorySource.album)
        browser.select(["travel-photo"])
        let preview = try #require(SamplePreview(browser: browser))
        #expect(preview.content == .landscape(.lake))
    }
}
