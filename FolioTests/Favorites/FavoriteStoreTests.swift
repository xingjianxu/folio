import Foundation
import Testing
@testable import Folio

@MainActor
struct FavoriteStoreTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "f\(UUID().uuidString.prefix(8))")
    private var url: URL { root.appending(path: "favorites.json") }

    private func resource(_ path: Data, directory: Bool = true) -> FolioResource {
        var value = FolioResource()
        value.id.source.instanceID = "instance"
        value.id.source.sourceID = "local"
        value.id.objectID = "object"
        value.address.local.path = path
        value.address.local.kind = directory ? .directory : .file
        value.capabilities.list = directory
        value.capabilities.read = true
        return value
    }

    @Test func relaunchKeepsPresentationNativePathsAndSiblingOrder() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        var group = Favorite(.group, name: "项目")
        group.workspaceID = UUID()
        group.placements = [.sidebar, .toolbar]
        let folder = Favorite(.group, name: "项目", in: group.id)
        let file = resource(Data([47, 255]), directory: false)
        var favorite = Favorite(.file(try SavedResource(file)), name: "封面", in: folder.id)
        favorite.icon = "photo"
        favorite.color = "blue"
        favorite.shortcut = "⌘1"
        let app = Favorite(.application(try SavedResource(resource(Data("/Editor.app".utf8)))), name: "编辑器")
        let command = Favorite(.command("reverseSort"), name: "反转排序", in: folder.id)
        let site = Favorite(.url(try #require(URL(string: "https://example.org"))), name: "文档")
        for entry in [group, folder, favorite, app, command, site] {
            try store.add(entry)
        }
        try store.move(command.id, into: folder.id, before: favorite.id)
        try store.move(site.id, into: folder.id)
        try store.move(app.id, into: nil, before: group.id)

        let reloaded = try FavoriteStore(url: url)
        #expect(reloaded.children() == [app, group])
        #expect(reloaded.children(of: group.id) == [folder])
        #expect(reloaded.children(of: folder.id).map(\.id) == [command.id, favorite.id, site.id])
        #expect(reloaded.entries == store.entries)
        #expect(try reloaded.resolve(favorite.id, current: file) == file)
        try reloaded.remove(group.id)
        #expect(try FavoriteStore(url: url).entries == [app])
    }

    @Test func legacyPanelOnlyFavoritesMoveToSidebarWithoutChangingOtherPlacements() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var group = Favorite(.group, name: "项目")
        group.workspaceID = UUID()
        let child = Favorite(.command("reverseSort"), name: "排序", in: group.id)
        var bookmark = Favorite(.group, name: "书签")
        bookmark.placements = [.toolbar]
        var shared = Favorite(.group, name: "共享")
        shared.placements = [.sidebar, .toolbar]
        let expected = [group, child, bookmark, shared]
        let encoded = try JSONEncoder().encode(expected)
        var entries = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        entries[0]["placements"] = ["floating"]
        entries[2]["placements"] = ["floating", "toolbar"]
        entries[3]["placements"] = ["sidebar", "floating", "toolbar"]
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "entries": entries])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: url)

        let store = try FavoriteStore(url: url)
        #expect(store.entries == expected)
        #expect(store.rows(at: .sidebar).map(\.entry) == [group, child, shared])
        #expect(store.rows(at: .toolbar).map(\.entry) == [bookmark, shared])
        #expect(try Data(contentsOf: url) == data)
        try store.update(group)
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("floating"))
        #expect(try FavoriteStore(url: url).entries == expected)

        entries[0]["placements"] = ["floating", "unknown"]
        let invalid = try JSONSerialization.data(withJSONObject: ["version": 1, "entries": entries])
        try invalid.write(to: url)
        #expect(throws: DecodingError.self) { _ = try FavoriteStore(url: url) }
        #expect(try Data(contentsOf: url) == invalid)
    }

    @Test func legacySeparatorsAreIgnoredWithoutLosingFavoritesOrRewritingOnOpen() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        struct LegacyDocument: Encodable {
            let version = 1
            let entries: [Favorite]
        }
        var group = Favorite(.group, name: "项目")
        group.placements = [.sidebar, .toolbar]
        let first = Favorite(.location(try SavedResource(resource(Data("/Album".utf8)))), name: "相册", in: group.id)
        let last = Favorite(.file(try SavedResource(resource(Data("/Draft".utf8), directory: false))),
                            name: "草稿", in: group.id)
        let separator = Favorite(.separator, name: "")
        let nested = Favorite(.separator, name: "", in: group.id)
        let data = try JSONEncoder().encode(LegacyDocument(entries: [separator, group, first, nested, last]))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: url)

        let store = try FavoriteStore(url: url)
        for placement in Favorite.Placement.allCases {
            #expect(store.rows(at: placement).map(\.entry) == [group, first, last])
        }
        #expect(throws: FavoriteStore.Failure.invalidTarget) { try store.add(separator) }
        #expect(try Data(contentsOf: url) == data)
        try store.move(last.id, into: group.id, before: first.id)
        #expect(try FavoriteStore(url: url).entries == [group, last, first])
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("separator"))
    }

    @Test func invalidMovesNeverChangeMemoryOrDisk() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let group = Favorite(.group, name: "组")
        let child = Favorite(.group, name: "子组", in: group.id)
        let leaf = Favorite(.command("reverseSort"), name: "反转排序")
        let original = [group, child, leaf]
        for entry in original { try store.add(entry) }
        #expect(throws: FavoriteStore.Failure.invalidTree) { try store.move(group.id, into: child.id) }
        #expect(throws: FavoriteStore.Failure.invalidTree) { try store.move(child.id, into: child.id) }
        #expect(throws: FavoriteStore.Failure.invalidTree) { try store.move(child.id, into: leaf.id) }
        #expect(throws: FavoriteStore.Failure.invalidTree) { try store.add(group) }
        #expect(throws: FavoriteStore.Failure.invalidTarget) {
            try store.add(Favorite(.url(url), name: "不能绕过文件身份检查"))
        }
        #expect(store.entries == original)
        #expect(try FavoriteStore(url: url).entries == original)
    }

    @Test func failedWritesAndMalformedDocumentsPreserveExistingData() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(throws: CocoaError.self) { try store.add(Favorite(.group, name: "组")) }
        #expect(store.entries.isEmpty)
        try FileManager.default.removeItem(at: url)
        let invalid = Data("not json".utf8)
        try invalid.write(to: url)
        #expect(throws: DecodingError.self) { _ = try FavoriteStore(url: url) }
        #expect(try Data(contentsOf: url) == invalid)
    }

    @Test func instanceSourceAndPermissionAreCheckedOnEveryRetry() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let file = resource(Data("/source.txt".utf8), directory: false)
        let entry = Favorite(.file(try SavedResource(file)), name: "文档")
        try store.add(entry)
        var denied = file
        denied.capabilities.read = false
        var otherLibrary = file
        otherLibrary.id.source.instanceID = "another"
        var otherSource = file
        otherSource.id.source.sourceID = "another"
        for replacement in [denied, otherLibrary, otherSource, nil] {
            #expect(try store.resolve(entry.id, current: replacement) == nil)
            #expect(try FavoriteStore(url: url).entries.first?.isUnavailable == true)
            #expect(try store.resolve(entry.id, current: file) == file)
            #expect(try FavoriteStore(url: url).entries == [entry])
        }
    }

    @Test func sameNameReplacementCannotBeOpenedAndRemovalLeavesBothDirectories() async throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let initial = root.appending(path: "project")
        let moved = root.appending(path: "original")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true)
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let source = LocalDirectorySource(context: context)
        let query = DirectoryQuery(location: nil, ascending: true, text: "", locate: false)
        let directory = try await source.list(query)
        let original = try #require(directory.resource)
        let entry = Favorite(.location(try SavedResource(original)), name: "项目")
        let store = try FavoriteStore(url: url)
        try store.add(entry)
        #expect(try await store.resolveLocation(entry.id, using: source) == directory.location)
        try files.moveItem(at: initial, to: moved)
        try files.createDirectory(at: initial, withIntermediateDirectories: false)
        let restored = try FavoriteStore(url: url)
        #expect(try await restored.resolveLocation(entry.id, using: source) == nil)
        let unavailable = try FavoriteStore(url: url)
        #expect(unavailable.entries.first?.isUnavailable == true)
        try unavailable.remove(entry.id)
        #expect(try FavoriteStore(url: url).entries.isEmpty)
        #expect(files.fileExists(atPath: initial.path))
        #expect(files.fileExists(atPath: moved.path))
    }
}

extension FavoriteStoreTests {
    @Test func sidebarDropsKeepParentOrderAndReferenceIdentityOnReload() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        var hidden = Favorite(.group, name: "工具栏")
        hidden.placements = [.toolbar]
        let parent = Favorite(.group, name: "作品")
        let child = Favorite(.group, name: "封面", in: parent.id)
        let item = Favorite(.command("reverseSort"), name: "排序", in: child.id)
        for entry in [hidden, parent, child, item] { try store.add(entry) }
        let source = try SavedResource(resource(Data("/Album".utf8)))
        let drag = FavoriteDrag.directory(source, name: "Album")
        try store.drop(drag, into: child.id, before: item.id)
        try store.drop(drag, into: child.id)
        let favorite = try #require(store.children(of: child.id).first)
        #expect(favorite.target == .location(source))
        #expect(store.children(of: child.id) == [favorite, item])
        #expect(store.sidebarRows(collapsed: [child.id]).map(\.id) == [parent.id, child.id])
        #expect(store.sidebarRows(collapsed: []).map(\.depth) == [0, 1, 2, 2])
        #expect(throws: FavoriteStore.Failure.invalidTree) {
            try store.drop(.favorite(parent.id), into: child.id)
        }
        try store.drop(.favorite(favorite.id), into: nil, before: parent.id)
        let restored = try FavoriteStore(url: url)
        #expect(restored.sidebarRows(collapsed: []).map(\.id) == [favorite.id, parent.id, child.id, item.id])
        #expect(restored.children(of: child.id) == [item])
    }

    @Test func deniedLocationIsPersistedAndCanBeRetried() async throws {
        struct Denied: DirectoryClient {
            func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
                throw DirectoryFailure(.accessDenied)
            }
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let folder = resource(Data("/Restricted".utf8))
        let favorite = Favorite(.location(try SavedResource(folder)), name: "Restricted")
        try store.add(favorite)
        do {
            _ = try await store.resolveLocation(favorite.id, using: Denied())
            Issue.record("拒绝访问的位置不应打开")
        } catch let failure as DirectoryFailure {
            #expect(failure.code == .accessDenied)
        }
        let restored = try FavoriteStore(url: url)
        #expect(restored.entries.first?.isUnavailable == true)
        var denied = folder
        denied.capabilities.list = false
        #expect(try restored.resolve(favorite.id, current: denied) == nil)
        #expect(try restored.resolve(favorite.id, current: folder) == folder)
        #expect(restored.entries == [favorite])
    }
}

extension FavoriteStoreTests {
    @Test func sidebarRespectsGlobalAndPrivateRootsIncludingDescendants() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        var one = SpaceConfiguration(name: "一", favoriteScope: .space)
        let two = SpaceConfiguration(name: "二", favoriteScope: .space)
        var group = Favorite(.group, name: "组")
        group.workspaceID = one.id
        let item = Favorite(.command("reverseSort"), name: "排序", in: group.id)
        let global = Favorite(.group, name: "共享")
        for entry in [global, group, item] { try store.add(entry) }
        let drag = FavoriteDrag.directory(try SavedResource(resource(Data("/Draft".utf8))), name: "Draft")
        try store.drop(drag, into: nil, space: one)
        try store.drop(drag, into: nil, space: two)
        try store.drop(drag, into: nil, space: two)
        let restored = try FavoriteStore(url: url)
        func rows(_ space: SpaceConfiguration) -> [String] {
            restored.sidebarRows(collapsed: [], space: space).map(\.entry.name)
        }
        #expect(rows(one) == ["组", "排序", "Draft"])
        #expect(rows(two) == ["Draft"])
        #expect(throws: FavoriteStore.Failure.invalidTree) {
            try restored.drop(.favorite(item.id), into: nil, space: two)
        }
        one.favoriteScope = .combined
        #expect(rows(one) == ["共享", "组", "排序", "Draft"])
        try restored.drop(.favorite(item.id), into: nil, space: one)
        #expect(restored.children().last?.workspaceID == one.id)
        one.favoriteScope = .global
        #expect(rows(one) == ["共享"])
    }
}
