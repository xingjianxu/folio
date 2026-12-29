import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserViewTests {
    @Test(arguments: BrowserSelectionMode.allCases)
    func namedViewsPreserveVisibleIDsAndExcludeHiddenRowsFromCommands(mode: BrowserSelectionMode) throws {
        let store = SavedViewStore(defaults: nil)
        let browser = BrowserState(items: SampleDirectorySource.rootItems + [
            BrowserItem(id: "other", name: "Photo 2.jpg", kind: .file),
            BrowserItem(id: "hidden", name: ".Photo.jpg", kind: .file)
        ])
        browser.selectionMode = mode
        let views = try #require(BrowserViews(browser: browser, store: store))
        browser.toggleHiddenItems()
        let ordinary = browser.viewConfiguration
        try views.saveAs("清单")
        let list = try #require(views.active)
        #expect(!views.showsBar)
        browser.toggleHiddenItems()
        browser.updateFilter("Photo")
        browser.viewColumns = [.kind]
        browser.reverseSortOrder()
        try views.saveAs("图像")
        let photos = try #require(views.active)
        #expect(views.showsBar)
        try views.rename(photos.id, to: " 照片 ")
        #expect(views.active?.name == "照片")
        #expect(views.active?.id == photos.id)
        #expect(views.named.first == list)
        try views.select(list.id)
        #expect(browser.viewConfiguration == ordinary)
        browser.select(["photo-2", "hidden", "notes"], focus: "notes")
        try views.select(photos.id)
        #expect(browser.viewConfiguration == photos.configuration)
        #expect(browser.selectedIDs == ["photo-2"])
        #expect(browser.focusedID != "notes")
        #expect(CommandContext(browser: browser).copyAsSelection?.values(.name) == ["Photo 2.jpg"])
        browser.updateFilter("")
        #expect(browser.selectedIDs == ["photo-2"])
        try views.select(list.id)
        #expect(browser.selectedIDs == ["photo-2"])
        try views.remove(list.id)
        #expect(!views.showsBar)
        #expect(views.active == nil)
        #expect(browser.viewConfiguration == ordinary)
        #expect(views.named.map(\.id) == [photos.id])
        #expect(browser.directory?.items.count == 6)
        try views.select(photos.id)
        browser.viewColumns = [.size]
        try views.update(photos.id)
        #expect(views.active?.configuration.columns == [.size])
        try views.select(nil)
        #expect(browser.viewConfiguration == ordinary)
        #expect(browser.selectedIDs == ["photo-2"])
    }

    @Test func staleDialogsCannotRecreateViewsOrChangeAnotherLocation() throws {
        let store = SavedViewStore(defaults: nil)
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let views = try #require(BrowserViews(browser: browser, store: store))
        try views.saveAs("清单")
        let list = try #require(views.active)
        try views.saveAs("副本")
        let copy = try #require(views.active)
        #expect(throws: SavedViewStore.Problem.duplicateName) { try views.rename(copy.id, to: "清单") }
        #expect(throws: SavedViewStore.Problem.emptyName) { try views.saveAs("  ") }
        #expect(views.active == copy)
        try store.removeView(copy.id, for: views.source)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.rename(copy.id, to: "失效") }
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.select(copy.id) }
        #expect(views.named == [list])
        try views.select(list.id)
        #expect(browser.navigate(to: SampleDirectorySource.empty))
        #expect(browser.namedViewID == nil)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.remove(list.id) }
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.saveAs("错误位置") }
        #expect(views.named == [list])
        let empty = try #require(BrowserViews(browser: browser, store: store))
        #expect(empty.named.isEmpty)
        try empty.saveAs("清单")
        #expect(empty.active?.id != list.id)
    }

    @Test func twoWindowsRestoreTheirOwnOrdinarySettings() throws {
        let store = SavedViewStore(defaults: nil)
        let first = BrowserState(items: SampleDirectorySource.rootItems)
        let second = BrowserState(items: SampleDirectorySource.rootItems)
        let views = try #require(BrowserViews(browser: first, store: store))
        let other = try #require(BrowserViews(browser: second, store: store))
        let ordinary = first.viewConfiguration
        try views.saveAs("清单")
        let list = try #require(views.active)
        second.reverseSortOrder()
        let reversed = second.viewConfiguration
        try other.select(list.id)
        #expect(second.viewConfiguration == ordinary)
        try views.select(nil)
        try other.select(nil)
        #expect(first.viewConfiguration == ordinary)
        #expect(second.viewConfiguration == reversed)
    }

    @Test func searchViewsFilterFreshResultsWithoutChangingTheSavedQuery() throws {
        let store = SavedViewStore(defaults: nil)
        var source = FolioSourceKey()
        source.instanceID = "fixture"
        source.sourceID = "local"
        var draft = SearchDraft()
        draft.text = "Report"
        let saved = try store.saveSearch(name: "报告", draft: draft, source: source, currentPath: Data("/".utf8))
        let display = SearchResultDisplay(source: .search(saved.id))
        let views = try #require(BrowserViews(browser: display, store: store))
        try views.saveAs("全部")
        let all = try #require(views.active)
        display.viewConfiguration.filter.text = ".pdf"
        try views.saveAs("文稿")
        let documents = try #require(views.active)
        func hit(_ name: String) -> SearchHit {
            var result = FolioSearchResult()
            result.resource.displayName = name
            result.resource.id.objectID = name
            return SearchHit(result: result)
        }
        let hits = [hit("Report.md"), hit("Report.pdf")]
        try views.select(all.id)
        #expect(display.visibleHits(hits).count == 2)
        try views.select(documents.id)
        #expect(display.visibleHits(hits + [hit("Report2.PDF")]).map(\.id) == ["Report.pdf", "Report2.PDF"])
        #expect(display.visibleHits([]).isEmpty)
        try views.remove(documents.id)
        #expect(store.searches(for: source) == [saved])
        #expect(display.visibleHits(hits).count == 2)
        try store.removeSearch(saved.id)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.saveAs("失效") }
    }

    private final class Collection: DirectoryClient {
        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            var source = FolioSourceKey()
            source.instanceID = "test"
            source.sourceID = "local"
            let location = BrowserLocation.collection("project", source: source)
            let items = SampleDirectorySource.rootItems.filter {
                query.locate || query.text.isEmpty || $0.name.contains(query.text)
            }
            return BrowserDirectory(location: location, name: "项目", items: items,
                                    locatedID: "photo-10", collection: CollectionContents())
        }
    }

    @Test func collectionReconcilesSelectionAfterQueryAndQuickFindDoesNotReplaceIt() async throws {
        let store = SavedViewStore(defaults: nil)
        let browser = BrowserState(client: Collection())
        await browser.loadPending()
        let views = try #require(BrowserViews(browser: browser, store: store))
        let filtered = NamedFileView(name: "照片", configuration: .init(filter: .init(text: "Photo")))
        let quick = NamedFileView(name: "定位", configuration: .init(filter: .init(text: "Photo", quickFind: true)))
        try store.save(filtered, for: views.source)
        try store.save(quick, for: views.source)
        browser.select(["notes", "photo-2"])
        try views.select(filtered.id)
        #expect(CommandContext(browser: browser).copyAsSelection == nil)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.select(quick.id) }
        await browser.loadPending()
        #expect(browser.selectedIDs == ["photo-2"])
        #expect(CommandContext(browser: browser).copyAsSelection?.values(.name) == ["Photo 2.jpg"])
        browser.updateFilter("")
        await browser.loadPending()
        #expect(browser.selectedIDs == ["photo-2"])
        try views.select(quick.id)
        await browser.loadPending()
        #expect(browser.isQuickFind)
        #expect(browser.selectedIDs == ["photo-2"])
        try views.remove(quick.id)
        await browser.loadPending()
        #expect(browser.collectionID == "project")
        #expect(browser.selectedIDs == ["photo-2"])
        #expect(browser.visibleItems.count == 4)
    }
}
