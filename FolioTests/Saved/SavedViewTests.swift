import Foundation
import Testing
@testable import Folio

@MainActor
struct SavedViewTests {
    private func source(_ instance: String = "fixture") -> FolioSourceKey {
        var source = FolioSourceKey()
        source.instanceID = instance
        source.sourceID = "local"
        return source
    }

    private func folder(_ instance: String) -> FileViewSource {
        var location = FolioLocation()
        location.source = source(instance)
        location.address.local.kind = .directory
        location.address.local.path = Data([47, 255])
        return .location(BrowserLocation(location))
    }

    @Test func twoViewsRoundTripInOneDirectoryWithoutSharingSelectionOrSettings() throws {
        let suite = "FolioViews." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedViewStore(defaults: defaults)
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let location = try #require(browser.viewSource)
        let standard = browser.viewConfiguration
        try store.saveStandard(standard, for: location)
        browser.viewKind = .gallery
        browser.viewColumns = [.size]
        browser.sortSpec = SortSpec(keys: [.desc(.size), .asc(.name())])
        browser.groupSpec = GroupSpec(levels: [.asc(.kind), .desc(.size)])
        browser.filterOptions = BrowserFilterOptions(syntax: .wildcard, caseSensitive: true,
                                                     multipleTerms: true, filterFolders: false)
        browser.updateFilter("Photo")
        let photos = NamedFileView(name: "照片", configuration: browser.viewConfiguration)
        try store.save(photos, for: location)
        let files = NamedFileView(name: "文件", configuration: FileViewConfiguration(
            columns: [.kind, .modified], filter: FileViewFilter(showsHidden: true)
        ))
        try store.save(files, for: location)
        let restored = SavedViewStore(defaults: defaults)
        let views = restored.namedViews(for: location)
        try #require(views == [photos, files])
        #expect(restored.standardView(for: location) == standard)
        let otherWindow = BrowserState(items: SampleDirectorySource.rootItems)
        #expect(otherWindow.restoreView(files.id, from: restored))
        otherWindow.select(["notes", "photo-2"])
        for _ in 0..<2 {
            #expect(otherWindow.restoreView(photos.id, from: restored))
            #expect(otherWindow.viewConfiguration == photos.configuration)
            #expect(otherWindow.visibleItems.map(\.id) == ["photo-10", "photo-2"])
            #expect(otherWindow.selectedIDs == ["photo-2"])
            #expect(otherWindow.restoreView(files.id, from: restored))
            #expect(otherWindow.viewConfiguration == files.configuration)
            #expect(otherWindow.visibleItems.count == 4)
            #expect(otherWindow.selectedIDs == ["photo-2"])
        }
        #expect(browser.viewConfiguration == photos.configuration)
        #expect(!otherWindow.applyViewConfiguration(standard, for: .location(SampleDirectorySource.projects)))
        #expect(otherWindow.viewConfiguration == files.configuration)
        try restored.removeView(photos.id, for: location)
        let reopened = SavedViewStore(defaults: defaults)
        #expect(reopened.namedViews(for: location) == [files])
        #expect(reopened.standardView(for: location) == standard)
        #expect(otherWindow.directory?.items.count == 4)
        #expect(!otherWindow.restoreView(photos.id, from: reopened))
        #expect(otherWindow.viewConfiguration == files.configuration)
        #expect(otherWindow.restoreView(nil, from: reopened))
        #expect(otherWindow.viewConfiguration == standard)
    }

    @Test func deletingAViewKeepsSearchAndAllOtherSourcesIncludingSamePathOnAnotherLibrary() throws {
        let suite = "FolioViews." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedViewStore(defaults: defaults)
        let localFiles = source()
        var draft = SearchDraft()
        draft.text = "报告"
        draft.target = .content
        draft.excludedPaths = "/private"
        var criterion = SearchCriterion()
        criterion.field = .rating
        criterion.value = "3"
        draft.groups = [SearchConditionGroup()]
        draft.groups[0].criteria = [criterion]
        draft.groups[0].combination = .none
        let path = Data([47, 255])
        let saved = try store.saveSearch(name: " 定稿 ", draft: draft, source: localFiles, currentPath: path)
        #expect(saved.name == "定稿")
        let search = FileViewSource.search(saved.id)
        let collection = FileViewSource.location(.collection("one", source: localFiles))
        let locations = [search, collection, folder("first"), folder("second")]
        let view = NamedFileView(name: "相同名称", configuration: FileViewConfiguration(kind: .board))
        for (index, location) in locations.enumerated() {
            let config = FileViewConfiguration(filter: FileViewFilter(text: String(index)))
            try store.saveStandard(config, for: location)
            try store.save(view, for: location)
        }
        try store.removeView(view.id, for: search)
        let restored = SavedViewStore(defaults: defaults)
        #expect(restored.searches(for: localFiles) == [saved])
        #expect(restored.searches(for: source("other")).isEmpty)
        for (index, location) in locations.enumerated() {
            #expect(restored.standardView(for: location)?.filter.text == String(index))
            #expect(restored.namedViews(for: location) == (location == search ? [] : [view]))
        }
        let session = SearchSession(draft: SearchDraft(), source: localFiles, currentPath: Data("/other".utf8)) { _, _ in }
        let result = try #require(restored.searches(for: localFiles).first)
        try session.open(result)
        #expect(session.viewSource == search)
        #expect(session.draft == draft)
        #expect(session.currentPath == path)
        let expected = try draft.makeRequest(source: localFiles, currentPath: path)
        #expect(try session.draft.makeRequest(source: localFiles, currentPath: session.currentPath) == expected)
        let unrelated = SearchSession(draft: SearchDraft(), source: source("other"), currentPath: nil) { _, _ in }
        #expect(throws: SavedViewStore.Problem.invalidSource) { try unrelated.open(result) }
        #expect(unrelated.viewSource == nil)
        session.draft.text = "修改"
        #expect(session.viewSource == nil)
        #expect(restored.searches(for: localFiles) == [saved])
        try restored.removeSearch(saved.id)
        #expect(restored.standardView(for: search) == nil)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try restored.save(view, for: search) }
        #expect(restored.namedViews(for: collection) == [view])
    }

    @Test func rejectInvalidAndDuplicateNamesButAllowRenameInPlace() throws {
        let store = SavedViewStore(defaults: nil)
        let location = folder("first")
        var view = NamedFileView(name: " 原名 ", configuration: FileViewConfiguration())
        try store.save(view, for: location)
        let duplicate = NamedFileView(name: "原名", configuration: FileViewConfiguration())
        #expect(throws: SavedViewStore.Problem.duplicateName) { try store.save(duplicate, for: location) }
        view.name = " "
        #expect(throws: SavedViewStore.Problem.emptyName) { try store.save(view, for: location) }
        view.name = "新名"
        try store.save(view, for: location)
        #expect(store.namedViews(for: location) == [view])
        #expect(throws: SearchProblem.self) {
            try store.saveSearch(name: "无条件", draft: SearchDraft(), source: self.source(), currentPath: nil)
        }
    }

    @Test func accessColumnMigrationUpdatesOldViewsOnce() throws {
        let suite = "FolioViews." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "FolioSavedViews.v1"
        let location = folder("legacy")
        let original = SavedViewStore(defaults: defaults)
        let size = FileListColumn(.standard(.size), width: 112)
        let old = FileViewConfiguration(columns: [.modified, .size], sort: SortSpec(keys: [.desc(.modified)]),
                                        filter: FileViewFilter(text: "Photo"), group: GroupSpec(levels: [.asc(.kind)]),
                                        listLayout: [FileListColumn(.standard(.modified)), size], listNameWidth: 250)
        try original.saveStandard(old, for: location)
        try original.save(NamedFileView(name: "旧视图", configuration: old), for: location)
        var draft = SearchDraft()
        draft.text = "Photo"
        let search = try original.saveSearch(name: "搜索", draft: draft, source: source(), currentPath: Data("/tmp".utf8))
        try original.saveStandard(old, for: .search(search.id))
        let stored = try #require(defaults.data(forKey: key))
        var legacy = try #require(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        legacy.removeValue(forKey: "columnLayoutVersion")
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: key)

        let upgraded = SavedViewStore(defaults: defaults)
        var expected = old
        expected.columns = [.size, .kind, .accessed]
        expected.listLayout = [size, FileListColumn(.standard(.kind)), FileListColumn(.standard(.accessed))]
        #expect(upgraded.standardView(for: location) == expected)
        #expect(upgraded.namedViews(for: location).first?.configuration == expected)
        #expect(upgraded.standardView(for: .search(search.id)) == old)
        expected.listLayout = [size]
        try upgraded.saveStandard(expected, for: location)
        #expect(SavedViewStore(defaults: defaults).standardView(for: location) == expected)
    }

    @Test func unreadableStorageIsNeverOverwritten() throws {
        let suite = "FolioViews." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = Data("incomplete".utf8)
        defaults.set(original, forKey: "FolioSavedViews.v1")
        let store = SavedViewStore(defaults: defaults)
        #expect(!store.isReadable)
        #expect(throws: SavedViewStore.Problem.unreadable) {
            try store.saveStandard(FileViewConfiguration(), for: self.folder("first"))
        }
        #expect(defaults.data(forKey: "FolioSavedViews.v1") == original)
    }

    private final class CollectionClient: DirectoryClient {
        let location: BrowserLocation
        var query: DirectoryQuery?
        let members = [BrowserItem(id: "a", name: "A", kind: .file), BrowserItem(id: "b", name: "B", kind: .file)]

        init(_ location: BrowserLocation) { self.location = location }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            self.query = query
            let results = members.filter { query.text.isEmpty || $0.name.contains(query.text) }
            return BrowserDirectory(location: location, name: "Collection", items: results,
                                    collection: CollectionContents())
        }
    }

    @Test func liveCollectionUsesExistingQueryAndRetainsMembershipAfterRemovingItsView() async throws {
        let client = CollectionClient(.collection("project", source: source()))
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let location = try #require(browser.viewSource)
        let store = SavedViewStore(defaults: nil)
        let standard = browser.viewConfiguration
        let view = NamedFileView(name: "筛选", configuration: FileViewConfiguration(
            sort: SortSpec(keys: [.desc(.name())]),
            filter: FileViewFilter(text: "A", showsHidden: true, caseSensitive: true)
        ))
        try store.save(view, for: location)
        browser.select(["a", "b"])
        #expect(browser.applyViewConfiguration(view.configuration, for: location))
        #expect(!browser.applyViewConfiguration(standard, for: location))
        await browser.loadPending()
        #expect(client.query?.location == client.location)
        #expect(client.query?.ascending == false)
        #expect(client.query?.excludeHidden == false)
        #expect(client.query?.options.caseSensitive == true)
        #expect(browser.selectedIDs == ["a"])
        #expect(browser.viewConfiguration == view.configuration)
        try store.removeView(view.id, for: location)
        #expect(browser.applyViewConfiguration(standard, for: location))
        await browser.loadPending()
        #expect(browser.visibleItems.map(\.id) == ["a", "b"])
        #expect(browser.selectedIDs == ["a"])
        #expect(browser.collectionID == "project")
    }
}
