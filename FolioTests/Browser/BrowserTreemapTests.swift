import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserTreemapTests {
    private func file(_ id: String, _ bytes: Int64?) -> BrowserItem {
        BrowserItem(id: id, name: "重名", kind: .file, byteCount: bytes)
    }

    @Test func proportionalTilesPreserveIdentityAndFitEachPane() {
        let items = [file("B", 20), file("C", 20), file("D", 5), file("A", 55), file("E", 0), file("F", nil)]
        let model = BrowserTreemap(items: items, sizes: DirectorySizes())
        #expect(model.entries.map(\.id) == ["A", "B", "C", "D", "E", "F"])
        #expect(model.summary.knownBytes == 100)
        #expect(model.summary.unknownCount == 1)
        #expect(model.tiles(in: .zero).isEmpty)
        for size in [CGSize(width: 620, height: 220), CGSize(width: 180, height: 480)] {
            let tiles = model.tiles(in: size)
            #expect(tiles.map(\.id) == ["A", "B", "C", "D"])
            for tile in tiles {
                let area = tile.rect.width * tile.rect.height
                let expected = size.width * size.height * CGFloat(tile.entry.bytes ?? 0) / 100
                #expect(abs(area - expected) < 0.001)
                #expect(CGRect(origin: .zero, size: size).contains(tile.rect))
                for other in tiles where other.id != tile.id {
                    let overlap = tile.rect.intersection(other.rect)
                    #expect(overlap.isEmpty || overlap.width * overlap.height < 0.001)
                }
            }
        }
    }

    @Test func emptyUnknownAndZeroDoNotReceiveAnArea() {
        for items in [[], [file("unknown", nil)], [file("empty", 0), file("unknown", nil)]] {
            let browser = BrowserState(items: items)
            let model = BrowserTreemap(items: browser.visibleItems, sizes: browser.directorySizes)
            #expect(model.tiles(in: CGSize(width: 200, height: 100)).isEmpty)
            #expect(model.summary.sizeDescription == BrowserSummary(browser: browser).sizeDescription)
            #expect(model.summary.knownBytes == (items.count == 2 ? 0 : nil))
        }
    }

    private final class Client: DirectorySizeClient {
        let folders = ["large", "empty", "denied", "manual"].map { name in
            var resource = FolioResource()
            resource.id.source.instanceID = "fixture"
            resource.id.source.sourceID = "local"
            resource.id.objectID = name
            resource.address.local.path = Data("/\(name)".utf8)
            resource.address.local.kind = .directory
            return BrowserItem(id: name, name: name, kind: .directory, byteCount: 4096, resource: resource)
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            let nested = query.location == folders.first?.destination
            let items = nested ? [BrowserItem(id: "data", name: "data", kind: .file, byteCount: 8000)] : folders
            return BrowserDirectory(location: query.location ?? BrowserLocation(id: "fixture"), name: "Fixture",
                                    items: items)
        }

        func measureDirectory(_ request: DirectorySizeQuery) async throws -> FolioDirectorySize? {
            switch String(decoding: request.location.address.local.path, as: UTF8.self) {
            case "/manual": return nil
            case "/denied": throw DirectoryFailure(.accessDenied)
            case "/empty": return FolioDirectorySize()
            default:
                return FolioDirectorySize.with {
                    $0.logicalBytes = 8000
                    $0.allocatedBytes = 8192
                    $0.fileCount = 1
                }
            }
        }
    }

    @Test func directoryMetadataNeverSubstitutesForMeasurementsAndNavigationInvalidatesSizes() async throws {
        let client = Client()
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let sizes = browser.directorySizes
        func model() -> BrowserTreemap { BrowserTreemap(items: browser.visibleItems, sizes: sizes) }
        let root = model()
        #expect(root.summary.knownBytes == nil)
        #expect(root.summary.unknownCount == 4)
        let locations = browser.visibleItems.compactMap(\.destination)
        for location in locations {
            await sizes.measure(location, using: client, policy: .default)?.value
        }
        let measured = model()
        #expect(measured.summary.knownBytes == 8000)
        #expect(measured.summary.unknownCount == 2)
        #expect(measured.summary.sizeDescription == BrowserSummary(browser: browser).sizeDescription)
        #expect(measured.tiles(in: CGSize(width: 180, height: 100)).map(\.id) == ["large"])
        let folder = try #require(client.folders.first?.destination)
        #expect(browser.navigate(to: folder))
        await browser.loadPending()
        #expect(sizes[folder] == .unmeasured)
        #expect(model().summary.knownBytes == measured.summary.knownBytes)
        #expect(model().summary.unknownCount == 0)
        #expect(model().summary.sizeDescription == BrowserSummary(browser: browser).sizeDescription)
    }

    @Test func namedTreemapUsesFilteredRowsAndKeepsSelection() throws {
        let browser = BrowserState(items: [BrowserItem(id: "A", name: "Notes", kind: .file, byteCount: 800),
                                           BrowserItem(id: "B", name: "Sun", kind: .file, byteCount: 200)])
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        try views.saveAs("列表")
        let list = try #require(views.active)
        browser.viewKind = .treemap
        browser.updateFilter("Sun")
        try views.saveAs("占用")
        let chart = try #require(views.active)
        try views.select(list.id)
        browser.select(["A", "B"])
        try views.select(chart.id)
        #expect(browser.presentedKind == .treemap)
        #expect(browser.selectedIDs == ["B"])
        let model = BrowserTreemap(items: browser.visibleItems, sizes: browser.directorySizes)
        #expect(model.entries.map(\.id) == ["B"])
        #expect(model.summary.knownBytes == 200)
        try views.select(list.id)
        #expect(browser.presentedKind == .list)
        #expect(browser.selectedIDs == ["B"])
    }
}
