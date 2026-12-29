import Foundation
import Testing
@testable import Folio

@MainActor
struct FavoriteViewTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var url: URL { root.appending(path: "favorites.json") }

    private var source: FolioSourceKey {
        var source = FolioSourceKey()
        source.instanceID = "fixture"
        source.sourceID = "local"
        return source
    }

    @Test func sharedProjectionsPreserveScopeInheritedOrderAndVisibilityOnReload() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let home = SpaceConfiguration()
        let other = SpaceConfiguration()
        var group = Favorite(.group, name: "项目")
        group.workspaceID = home.id
        let folder = Favorite(.group, name: "资料", in: group.id)
        let search = Favorite(.search(UUID(), viewID: UUID()), name: "搜索视图", in: folder.id)
        let location = BrowserLocation.collection("art", source: source)
        let collection = Favorite(.collection(location, viewID: nil), name: "集合", in: folder.id)
        var global = Favorite(.collection(location, viewID: UUID()), name: "集合视图")
        global.placements = [.floating, .toolbar]
        for entry in [group, folder, search, collection, global] { try store.add(entry) }
        #expect(store.rows(at: .toolbar, space: home).map(\.id) == [global.id])
        #expect(store.rows(at: .floating, space: home).map(\.id) == [global.id])
        group.placements = Set(Favorite.Placement.allCases)
        try store.update(group)
        try store.drop(.favorite(collection.id), into: folder.id, before: search.id, space: home, placement: .toolbar)
        let reopened = try FavoriteStore(url: url)
        for placement in Favorite.Placement.allCases {
            let extra = placement == .sidebar ? [] : [global.id]
            #expect(reopened.rows(at: placement, space: home).map(\.id)
                    == [group.id, folder.id, collection.id, search.id] + extra)
            #expect(reopened.rows(at: placement, space: other).map(\.id) == extra)
            #expect(reopened.rows(at: placement, collapsed: [folder.id], space: home).map(\.id)
                    == [group.id, folder.id] + extra)
        }
        try reopened.drop(.favorite(global.id), into: nil, space: home, placement: .sidebar)
        #expect(reopened.rows(at: .sidebar, space: other).map(\.id) == [global.id])
        try reopened.drop(.favorite(search.id), into: nil, space: home, placement: .floating)
        #expect(reopened.children().last?.placements == group.placements)
        #expect(!reopened.contains(search, in: other))
        try reopened.remove(group.id)
        #expect(!reopened.contains(collection, in: home))
        #expect(reopened.contains(global, in: other))
    }

    @Test func removedSearchOrViewNeverFallsBackToSameNameOrOtherInstance() throws {
        let views = SavedViewStore(defaults: nil)
        var draft = SearchDraft()
        draft.text = "Notes"
        let path = Data([47, 255])
        let search = try views.saveSearch(name: "Notes", draft: draft, source: source, currentPath: path)
        let view = NamedFileView(name: "文本", configuration: .init(filter: .init(text: ".txt")))
        try views.save(view, for: .search(search.id))
        let target = Favorite.Target.search(search.id, viewID: view.id)
        let (saved, named) = try target.resolveSearch(for: source, in: views)
        #expect(saved == search)
        #expect(named == view)
        var other = source
        other.instanceID = "another"
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try target.resolveSearch(for: other, in: views) }
        try views.removeView(view.id, for: .search(search.id))
        try views.save(NamedFileView(name: view.name, configuration: .init()), for: .search(search.id))
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try target.resolveSearch(for: source, in: views) }
        try views.removeSearch(search.id)
        try views.saveSearch(name: search.name, draft: draft, source: source, currentPath: path)
        let plain = Favorite.Target.search(search.id, viewID: nil)
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try plain.resolveSearch(for: source, in: views) }
    }

    @Test func collectionRequiresExactRecordAndSourceAndExistingView() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let views = SavedViewStore(defaults: nil)
        let location = BrowserLocation.collection("one", source: source)
        let view = NamedFileView(name: "项目", configuration: .init(kind: .board))
        try views.save(view, for: .location(location))
        let entry = Favorite(.collection(location, viewID: view.id), name: "项目")
        try store.add(entry)
        let visit = FavoriteNavigation(entry: entry, space: SpaceConfiguration(), store: store,
                                       presentation: FavoritePresentation(), views: views)
        var result = CollectionContents()
        result.collection.id = "one"
        var snapshot = BrowserDirectory(location: location, name: "项目", items: [], collection: result)
        try visit.validate(snapshot)
        var other = source
        other.sourceID = "unrelated"
        var replaced = BrowserDirectory(location: .collection("one", source: other), name: "项目", items: [], collection: result)
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try visit.validate(replaced) }
        replaced = snapshot
        replaced.collection?.collection.id = "two"
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try visit.validate(replaced) }
        try views.removeView(view.id, for: .location(location))
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try visit.validate(snapshot) }
        snapshot.collection = nil
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try visit.validate(snapshot) }
    }

    private final class Folders: DirectoryClient {
        var target: BrowserDirectory
        var denied = false
        let home: BrowserDirectory

        init(home: BrowserDirectory, target: BrowserDirectory) {
            self.home = home
            self.target = target
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            if denied { throw DirectoryFailure(.accessDenied) }
            return query.location == target.location ? target : home
        }
    }

    @Test func directoryVisitValidatesActualResponseBeforeChangingLocationOrHistory() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let views = SavedViewStore(defaults: nil)
        var file = FolioResource()
        file.id.source = source
        file.id.objectID = "original"
        file.address.local.kind = .directory
        file.address.local.path = Data("/folder".utf8)
        file.capabilities.list = true
        let reference = try SavedResource(file)
        let location = BrowserLocation(reference.location)
        let start = try #require(location.replacingPath(Data("/".utf8)))
        let folders = Folders(home: .init(location: start, name: "Home", items: [], cursor: FolioEventCursor()),
                              target: .init(location: location, name: "Folder", items: [], resource: file))
        let browser = BrowserState(client: folders)
        await browser.loadPending()
        let view = NamedFileView(name: "Grid", configuration: .init(kind: .grid))
        try views.save(view, for: .location(location))
        let entry = Favorite(.directoryView(reference, view.id), name: view.name)
        try store.add(entry)
        let visit = FavoriteNavigation(entry: entry, space: SpaceConfiguration(), store: store,
                                       presentation: FavoritePresentation(), views: views)
        folders.target.resource?.id.objectID = "replacement"
        browser.navigate(to: location, favorite: visit)
        await browser.loadPending()
        #expect(browser.currentLocation == start)
        #expect(!browser.canGoBack)
        #expect(browser.subscriptionID != nil)
        #expect(store.entries.first?.isUnavailable == true)
        folders.target.resource = file
        browser.navigate(to: location, favorite: visit)
        try views.removeView(view.id, for: .location(location))
        await browser.loadPending()
        #expect(browser.currentLocation == start)
        #expect(browser.namedViewID == nil)
        try views.save(view, for: .location(location))
        browser.navigate(to: location, favorite: visit)
        await browser.loadPending()
        #expect(browser.currentLocation == location)
        #expect(browser.viewKind == .grid)
        #expect(browser.namedViewID == view.id)
        #expect(browser.canGoBack)
        #expect(try FavoriteStore(url: url).entries == [entry])
        folders.denied = true
        browser.navigate(to: location, favorite: visit)
        await browser.loadPending()
        #expect(browser.directory == nil)
        #expect(browser.failedLocation == location)
        #expect(browser.errorMessage != nil)
        folders.denied = false
        browser.retryLoad()
        await browser.loadPending()
        #expect(browser.currentLocation == location)
        #expect(browser.namedViewID == view.id)
        #expect(store.entries == [entry])
    }
}
