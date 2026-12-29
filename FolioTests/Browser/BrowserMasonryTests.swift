import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserMasonryTests {
    @Test func activationIdentityChangesWithTheSlotResourceOrOriginalPath() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, root in
            let first = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let replacement = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            let location = browser.currentLocation
            let activation = BrowserFileGrid.ActivationIdentity(first, in: location)
            #expect(activation != BrowserFileGrid.ActivationIdentity(replacement, in: location))

            var updated = first
            updated.resource?.sizeBytes = 42
            updated.byteCount = 42
            #expect(activation == BrowserFileGrid.ActivationIdentity(updated, in: location))

            // The localFiles keeps the object ID when an ordinary file is renamed.
            updated.resource?.address.local.path = Data(root.appending(path: "Renamed.txt").path.utf8)
            #expect(updated.resource?.id == first.resource?.id)
            #expect(activation != BrowserFileGrid.ActivationIdentity(updated, in: location))
        }
    }

    @Test func mixedRatiosUseShortestColumnAndReportIntersectingRows() throws {
        let grid = try #require(BrowserGridLayout(kind: .masonry, size: nil, width: 320))
        #expect(grid.count == 2 && grid.masonry)
        let layout = MasonryLayout(grid: grid, total: 5, flat: true, ratios: [0: 0.5, 1: 2])
        #expect(layout[0].minY == layout[1].minY)
        #expect(layout[0].height < layout[1].height)
        #expect(layout[2].minX == layout[0].minX)
        #expect(layout[2].minY == layout[0].maxY + BrowserGridLayout.gap)
        #expect(layout[2].minY < layout[1].maxY)
        #expect(layout.visibleRows(offset: layout[2].minY, viewport: 50) == 1..<3)
        for index in 0..<5 {
            for later in (index + 1)..<5 {
                #expect(!layout[index].intersects(layout[later]))
            }
        }
    }

    @Test func missingInvalidAndExtremeDimensionsRemainBounded() throws {
        let file = BrowserItem(id: "one", name: "Photo.png", kind: .file)
        let other = BrowserItem(id: "two", name: file.name, kind: .file)
        for (width, height) in [(0, 0), (30, 0), (0, 30), (-1, 30)] {
            let size = MasonryLayout.Measurement(file, width: width, height: height)
            #expect(size.ratio == 1)
            #expect(!size.matches(other))
            var changed = file
            changed.byteCount = 15
            #expect(!size.matches(changed))
        }
        #expect(MasonryLayout.Measurement(file, width: 1, height: .max).ratio == 3)
        let tiny = try #require(BrowserGridLayout(kind: .masonry, size: .large, width: 0))
        #expect(tiny.count == 1 && tiny.edge > 0)
        let layout = MasonryLayout(grid: tiny, total: 3, flat: false, ratios: [:])
        let loaded = MasonryLayout(grid: tiny, total: 3, flat: false, ratios: [0: 1])
        #expect((0..<3).allSatisfy { layout[$0] == loaded[$0] })
        #expect(layout.visibleRows(offset: 0, viewport: 500) == 0..<3)
        #expect(layout.visibleRows(offset: layout.height, viewport: 1).isEmpty)
    }

    @Test func virtualPagesRetainAbsoluteIndicesAndViewportAcrossWidths() throws {
        for width: CGFloat in [170, 570, 900] {
            let grid = try #require(BrowserGridLayout(kind: .masonry, size: .small, width: width))
            let plan = MasonryLayout(grid: grid, total: 1_000_000, flat: false,
                                     ratios: [0: 2, 127: 3, 128: 0.5, 999_999: 0.7])
            for index in [0, 126, 127, 128, 129, 680_000, 999_999] {
                let rows = plan.visibleRows(offset: plan[index].midY, viewport: 200)
                #expect(rows.contains(index))
                #expect(rows.count < DirectoryWindow.size)
            }
            #expect(plan[128].minY >= plan[127].maxY)
            #expect(plan.height >= plan[999_999].maxY)
        }
    }

    @Test func recursiveLayoutKeepsDirectoryViewAndOriginalIds() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Photo.png"]) { browser, root in
            let nested = root.appending(path: "subfolder/Photo.png")
            try Data("invalid".utf8).write(to: nested)
            browser.viewKind = .masonry
            browser.showFlat(FlatOptions())
            await browser.loadPending()
            #expect(browser.presentedKind == .masonry)
            let items = browser.visibleItems
            let photo = try #require(items.first { $0.flatOrigin?.label == nested.deletingLastPathComponent().path })
            browser.selectGridItem(photo, in: items, toggle: false, anchor: nil)
            browser.flatMasonry = false
            #expect(browser.presentedKind == .list && browser.viewKind == .masonry)
            #expect(browser.arrangementAnchor == photo.id)
            browser.flatMasonry = true
            browser.showFlatOrigin()
            await browser.loadPending()
            #expect(browser.flatOptions == nil && browser.presentedKind == .masonry)
            #expect(browser.selectedIDs == [photo.id] && browser.revealID == photo.id)
            #expect(try Data(contentsOf: nested) == Data("invalid".utf8))
        }
    }
}
