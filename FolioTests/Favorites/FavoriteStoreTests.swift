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
        #expect(favorite.target.matchesFile(file))
        try reloaded.remove(group.id)
        #expect(try FavoriteStore(url: url).entries == [app])
    }

    @Test func legacyPlacementsShareOneListWithoutRewritingOnOpenOrDuplicatingDirectories() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var group = Favorite(.group, name: "项目")
        group.workspaceID = UUID()
        let child = Favorite(.command("reverseSort"), name: "排序", in: group.id)
        let reference = try SavedResource(resource(Data("/Album".utf8)))
        let bookmark = Favorite(.location(reference), name: "相册")
        let sidebar = Favorite(.location(try SavedResource(resource(Data("/Draft".utf8)))), name: "草稿")
        let shared = Favorite(.group, name: "共享")
        let expected = [group, child, bookmark, sidebar, shared]
        let encoded = try JSONEncoder().encode(expected)
        var entries = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        entries[0]["placements"] = ["floating"]
        entries[2]["placements"] = ["toolbar"]
        entries[3]["placements"] = ["sidebar"]
        entries[4]["placements"] = ["sidebar", "floating", "toolbar"]
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "entries": entries])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: url)

        let store = try FavoriteStore(url: url)
        #expect(store.entries == expected)
        #expect(store.rows().map(\.entry) == expected)
        let space = SpaceConfiguration()
        #expect(store.rows(space: space).map(\.entry) == [bookmark, sidebar, shared])
        try store.add([FavoriteResource(saved: reference, name: "相册")], in: space)
        try store.drop(.directory(reference, name: "相册"), into: nil, before: sidebar.id, space: space)
        #expect(try Data(contentsOf: url) == data)
        try store.update(group)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let rewritten = try #require(saved["entries"] as? [[String: Any]])
        #expect(rewritten.allSatisfy { $0["placements"] as? [String] == ["sidebar", "toolbar"] })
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
        let group = Favorite(.group, name: "项目")
        let first = Favorite(.location(try SavedResource(resource(Data("/Album".utf8)))), name: "相册", in: group.id)
        let last = Favorite(.file(try SavedResource(resource(Data("/Draft".utf8), directory: false))),
                            name: "草稿", in: group.id)
        let separator = Favorite(.separator, name: "")
        let nested = Favorite(.separator, name: "", in: group.id)
        let data = try JSONEncoder().encode(LegacyDocument(entries: [separator, group, first, nested, last]))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: url)

        let store = try FavoriteStore(url: url)
        #expect(store.rows().map(\.entry) == [group, first, last])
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

    @Test func toggleRemovesOnlyMatchingVisibleReferencesAndPreservesStateOnFailure() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let current = SpaceConfiguration(favoriteScope: .combined)
        let other = SpaceConfiguration(favoriteScope: .space)
        let ref = try SavedResource(resource(Data("/Album".utf8)))
        let album = FavoriteResource(saved: ref, name: "Album")
        let group = Favorite(.group, name: "全球")
        let grouped = Favorite(.location(ref), name: "相册", in: group.id)
        var local = Favorite(.location(ref), name: "项目相册")
        local.workspaceID = current.id
        var hidden = Favorite(.location(ref), name: "另一空间")
        hidden.workspaceID = other.id
        let view = Favorite(.directoryView(ref, UUID()), name: "同目录视图")
        let replacement = try SavedResource(resource(Data("/Other".utf8)))
        let different = Favorite(.location(replacement), name: "其他目录")
        let original = [group, grouped, local, hidden, view, different]
        for entry in original { try store.add(entry) }
        #expect(store.change(for: album, in: current) == .remove)

        let files = FileManager.default
        let backup = root.appending(path: "backup.json")
        try files.moveItem(at: url, to: backup)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) { try store.toggle(album, in: current) }
        #expect(store.entries == original)
        #expect(try FavoriteStore(url: backup).entries == original)
        try files.removeItem(at: url)
        try files.moveItem(at: backup, to: url)

        try store.toggle(album, in: current)
        #expect(store.entries == [group, hidden, view, different])
        #expect(try FavoriteStore(url: url).entries == store.entries)
        #expect(store.change(for: album, in: current) == .add)
        #expect(store.change(for: album, in: other) == .remove)
        try store.toggle(album, in: current)
        #expect(store.entries.last?.target == .location(ref))
        #expect(store.entries.last?.workspaceID == nil)
    }

    @Test func unsupportedFavoritesDoNotRunOrInvalidateTheLibrary() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let folder = try SavedResource(resource(Data("/Folder".utf8)))
        let supported = Favorite(.location(folder), name: "目录")
        try store.add(supported)
        let old: [Favorite.Target] = [.command("reverseSort"), .url(try #require(URL(string: "https://example.org"))),
                                       .application(folder)]
        for target in old { try store.add(Favorite(target, name: "旧版")) }
        let reloaded = try FavoriteStore(url: url)
        let original = try Data(contentsOf: url)
        let browser = BrowserState()
        let sort = browser.sortSpec
        #expect(reloaded.entries.first == supported)
        #expect(!supported.target.unsupported)
        for entry in reloaded.entries.dropFirst() {
            #expect(entry.target.unsupported)
            let presentation = FavoritePresentation()
            presentation.open(entry, in: browser, space: SpaceConfiguration(), store: reloaded, commands: CommandPresentation())
            #expect(presentation.message?.contains("不支持") == true)
        }
        #expect(browser.sortSpec == sort)
        #expect(try Data(contentsOf: url) == original)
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
            #expect(!entry.target.matchesFile(replacement))
            #expect(entry.target.matchesFile(file))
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
        let browser = BrowserState(client: source)
        await browser.loadPending()
        let space = SpaceConfiguration()
        let visit = FavoriteNavigation(entry: entry, space: space, store: store, presentation: FavoritePresentation())
        browser.navigate(to: directory.location, favorite: visit)
        await browser.loadPending()
        #expect(visit.presentation.message == nil && browser.currentLocation == directory.location)
        try files.moveItem(at: initial, to: moved)
        try files.createDirectory(at: initial, withIntermediateDirectories: false)
        let restored = try FavoriteStore(url: url)
        let second = FavoriteNavigation(entry: entry, space: space, store: restored, presentation: FavoritePresentation())
        browser.navigate(to: directory.location, favorite: second)
        await browser.loadPending()
        #expect(second.presentation.message != nil)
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
        let parent = Favorite(.group, name: "作品")
        let child = Favorite(.group, name: "封面", in: parent.id)
        let item = Favorite(.command("reverseSort"), name: "排序", in: child.id)
        for entry in [parent, child, item] { try store.add(entry) }
        let source = try SavedResource(resource(Data("/Album".utf8)))
        let drag = FavoriteDrag.directory(source, name: "Album")
        try store.drop(drag, into: child.id, before: item.id)
        try store.drop(drag, into: child.id)
        let favorite = try #require(store.children(of: child.id).first)
        #expect(favorite.target == .location(source))
        #expect(store.children(of: child.id) == [favorite, item])
        #expect(store.rows(collapsed: [child.id]).map(\.id) == [parent.id, child.id])
        #expect(store.rows().map(\.depth) == [0, 1, 2, 2])
        #expect(throws: FavoriteStore.Failure.invalidTree) {
            try store.drop(.favorite(parent.id), into: child.id)
        }
        try store.drop(.favorite(favorite.id), into: nil, before: parent.id)
        let restored = try FavoriteStore(url: url)
        #expect(restored.rows().map(\.id) == [favorite.id, parent.id, child.id, item.id])
        #expect(restored.children(of: child.id) == [item])
    }

    @Test func deniedLocationIsPersistedAndCanBeRetried() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FavoriteStore(url: url)
        let folder = resource(Data("/Restricted".utf8))
        let favorite = Favorite(.location(try SavedResource(folder)), name: "Restricted")
        try store.add(favorite)
        final class Folders: DirectoryClient {
            var item: FolioResource?
            func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
                guard let item, let location = query.location else { throw DirectoryFailure(.accessDenied) }
                return BrowserDirectory(location: location, name: "Restricted", items: [], resource: item)
            }
        }
        let source = Folders()
        let browser = BrowserState(client: source)
        let target = try #require(favorite.target.location)
        let space = SpaceConfiguration()
        func retry(_ store: FavoriteStore) async {
            let visit = FavoriteNavigation(entry: favorite, space: space, store: store, presentation: FavoritePresentation())
            browser.navigate(to: target, favorite: visit)
            await browser.loadPending()
        }
        await retry(store)
        let restored = try FavoriteStore(url: url)
        #expect(restored.entries.first?.isUnavailable == true)
        source.item = folder
        source.item?.capabilities.list = false
        await retry(restored)
        #expect(restored.entries.first?.isUnavailable == true)
        source.item = folder
        await retry(restored)
        #expect(browser.currentLocation == target)
        #expect(try FavoriteStore(url: url).entries == [favorite])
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
            restored.rows(space: space).map(\.entry.name)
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
