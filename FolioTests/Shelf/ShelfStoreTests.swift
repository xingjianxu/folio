import Foundation
import Testing
@testable import Folio

@MainActor
struct ShelfStoreTests {
    private let root = URL.temporaryDirectory.appending(path: "s\(UUID().uuidString.prefix(8))")
    private var url: URL { root.appending(path: "shelves.json") }

    private func file(_ id: String) -> FolioResource {
        var resource = FolioResource()
        resource.id.source.instanceID = "instance"
        resource.id.source.sourceID = "local"
        resource.id.objectID = id
        resource.address.local.path = Data("/\(id)/Cover.png".utf8)
        resource.address.local.kind = .file
        resource.displayName = "Cover.png"
        resource.capabilities.read = true
        return resource
    }

    @Test func globalAndPrivateShelvesFollowSpaceIdentityAcrossWindowsAndRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = root.appending(path: "windows.json")
        let sessions = try WindowSessionStore(url: windows)
        let first = sessions.open(UUID(), multiple: false) { _ in }
        let second = sessions.open(UUID(), multiple: false) { _ in }
        let original = first.space
        var project = SpaceConfiguration(name: "项目")
        try sessions.addSpace(project)
        try sessions.activate(project.id, in: second)
        let store = try ShelfStore(url: url)
        let shared = try #require(store.visible().first?.id)
        let personal = try await store.add(named: "草稿", for: second.space)
        let delivery = try await store.add(named: "交付")
        try await store.edit(personal, in: second.space) { try $0.collect([file("a")]) }
        try await store.edit(shared, in: first.space) { try $0.collect([file("a")]) }
        #expect(store.visible(in: second.space).first?.entries.count == 1)
        #expect(store.visible(in: first.space).map(\.id) == [shared, delivery])
        await #expect(throws: ShelfStore.Failure.missingShelf) {
            try await store.edit(personal, in: first.space) { $0.clear() }
        }
        await #expect(throws: ShelfStore.Failure.missingShelf) { try await store.remove(personal, in: first.space) }
        project.name = "改名"
        try sessions.updateSpace(project)
        sessions.terminate()

        let restored = try WindowSessionStore(url: windows)
        let reopened = try ShelfStore(url: url)
        let space = try #require(restored.spaces.last)
        #expect(space == project)
        #expect(reopened.visible(in: space).map(\.name) == ["暂存区", "草稿", "交付"])
        #expect(reopened.visible(in: space)[1].entries.count == 1)
        try await reopened.remove(shared)
        #expect(reopened.visible(in: space).map(\.id) == [delivery, personal])
        await #expect(throws: ShelfStore.Failure.lastGlobalShelf) { try await reopened.remove(delivery) }
        try restored.removeSpace(project.id)
        #expect(restored.spaces == [original])
        #expect(try ShelfStore(url: url).visible(in: original).map(\.id) == [delivery])
    }

    @Test func collectionReturnsOriginalRowsAndRestoresManualOrderGroupsAndNativeBytes() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ShelfStore(url: url)
        let shelf = try #require(store.visible().first?.id)
        let a = file("a")
        var moved = a
        moved.address.local.path = Data("/New/Cover.png".utf8)
        var b = file("b")
        b.address.local.path = Data([47, 0xFF])
        var localFiles = a
        localFiles.id.source.instanceID = "localFiles"
        var source = a
        source.id.source.sourceID = "disk"
        let ids = try await store.edit(shelf) { try $0.collect([a, b, localFiles, source, moved]) }
        #expect(ids[0] == ids[4])
        #expect(Set(ids).count == 4)
        let group = try await store.edit(shelf) { try $0.addGroup(named: "封面") }
        try await store.edit(shelf) { draft in
            try draft.move(ids[1], into: group)
            try draft.move(ids[3], into: group, before: ids[1])
            try draft.move(ids[2], into: nil, before: ids[0])
            #expect(try draft.collect([b, a], into: group) == [ids[1], ids[0]])
        }
        let restored = try ShelfStore(url: url)
        let snapshot = try #require(restored.visible().first)
        #expect(snapshot.entries.map(\.id) == [ids[2], ids[0], ids[3], ids[1]])
        #expect(snapshot.groups.map(\.name) == ["封面"])
        #expect(snapshot.entries.map(\.groupID) == [nil, nil, group, group])
        #expect(snapshot.entries.map(\.source) == (try [localFiles, a, source, b].map(SavedResource.init)))
        try await restored.edit(shelf) {
            try $0.removeGroup(group)
            $0.remove(ids[2])
        }
        let updated = try #require(try ShelfStore(url: url).visible().first)
        #expect(updated.groups.isEmpty)
        #expect(updated.entries.allSatisfy { $0.groupID == nil })
        #expect(updated.entries.map(\.id) == [ids[0], ids[3], ids[1]])
    }

    @Test func groupChangesPreserveOrderAndRejectStaleIDsAndAmbiguousNames() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ShelfStore(url: url)
        let shelf = try #require(store.visible().first?.id)
        let ids = try await store.edit(shelf) { try $0.collect([file("a"), file("b")]) }
        let first = try await store.edit(shelf) { try $0.addGroup(named: "  草稿  ") }
        let second = try await store.edit(shelf) { try $0.addGroup(named: "定稿") }
        try await store.edit(shelf) { draft in
            try draft.move(ids[0], into: first)
            #expect(try draft.collect([file("a")], into: second) == [ids[0]])
            #expect(draft.entries.first?.groupID == first)
            try draft.move(ids[0], into: second)
            try draft.move(ids[1], into: first)
            try draft.move(ids[1], into: nil)
            try draft.removeGroup(first)
        }
        let saved = try #require(try ShelfStore(url: url).visible().first)
        #expect(saved.groups.map(\.name) == ["定稿"])
        #expect(saved.entries.map(\.id) == ids)
        #expect(saved.entries.map(\.groupID) == [second, nil])
        for name in ["  ", "未分组", " 定稿 "] {
            await #expect(throws: ShelfStore.Failure.invalidGroupName) {
                try await store.edit(shelf) { try $0.addGroup(named: name) }
            }
        }
        await #expect(throws: ShelfStore.Failure.missingGroup) {
            try await store.edit(shelf) { try $0.move(ids[0], into: first) }
        }
        await #expect(throws: ShelfStore.Failure.missingGroup) {
            try await store.edit(shelf) { try $0.removeGroup(first) }
        }
        await #expect(throws: ShelfStore.Failure.missingEntry) {
            try await store.edit(shelf) { try $0.move(UUID(), into: second) }
        }
        #expect(try ShelfStore(url: url).visible().first == saved)
    }

    @Test func flatReorderingAcrossGroupsPreservesEveryMembership() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ShelfStore(url: url)
        let shelf = try #require(store.visible().first?.id)
        let group = try await store.edit(shelf) { try $0.addGroup(named: "附件") }
        let ids = try await store.edit(shelf) { try $0.collect([file("a"), file("b"), file("c")]) }
        try await store.edit(shelf) {
            try $0.move(ids[2], into: group)
            try $0.reorder(ids[2], before: ids[0])
            try $0.reorder(ids[0])
        }
        await #expect(throws: ShelfStore.Failure.missingEntry) {
            try await store.edit(shelf) { try $0.reorder(ids[0], before: UUID()) }
        }
        let entries = try #require(try ShelfStore(url: url).visible().first?.entries)
        #expect(entries.map(\.id) == [ids[2], ids[1], ids[0]])
        #expect(entries.map(\.groupID) == [group, nil, nil])
    }

    @Test func retryRequiresExactIdentityAddressAndFreshPermissions() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ShelfStore(url: url)
        let shelf = try #require(store.visible().first?.id)
        var folder = file("é")
        folder.address.local.kind = .directory
        folder.capabilities.list = true
        var other = folder
        other.id.objectID = "e\u{301}"
        var moved = folder
        moved.address.local.path = Data("/other".utf8)
        var denied = folder
        denied.capabilities.list = false
        let rows = try await store.edit(shelf) { try $0.collect([folder, other]) }
        #expect(rows[0] != rows[1])
        let cases: [(FolioResource?, SavedShelf.Entry.Problem)] = [
            (nil, .unavailable), (other, .changed), (moved, .changed), (denied, .denied)
        ]
        for (current, problem) in cases {
            let result = try await store.edit(shelf) { try $0.resolve(rows[0], current: current) }
            #expect(result == nil)
            #expect(try ShelfStore(url: url).visible().first?.entries.first?.problem == problem)
            let recovered = try await store.edit(shelf) { try $0.resolve(rows[0], current: folder) }
            #expect(recovered == folder)
            #expect(try ShelfStore(url: url).visible().first?.entries.first?.problem == nil)
        }
    }

    @Test func invalidEditsAndFailedWritesPreserveThePreviousSnapshot() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ShelfStore(url: url)
        let id = try #require(store.visible().first?.id)
        let row = try #require(try await store.edit(id) { try $0.collect([file("a")]) }.first)
        let original = store.visible()
        let bytes = try Data(contentsOf: url)
        await #expect(throws: ShelfStore.Failure.invalidShelf) { try await store.add(named: "  ") }
        await #expect(throws: ShelfStore.Failure.missingGroup) {
            try await store.edit(id) { try $0.move(row, into: UUID()) }
        }
        await #expect(throws: ShelfStore.Failure.missingEntry) {
            try await store.edit(id) { try $0.move(row, into: nil, before: UUID()) }
        }
        await #expect(throws: InvalidBrowse.self) {
            try await store.edit(id) { try $0.collect([file("b"), FolioResource()]) }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        await #expect(throws: CocoaError.self) { try await store.edit(id) { $0.clear() } }
        #expect(store.visible() == original)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func overlappingWritesPersistBothEdits() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ShelfStore(url: url)
        let id = try #require(store.visible().first?.id)
        let first = file("a")
        let second = file("b")
        async let a = store.edit(id) { try $0.collect([first]) }
        async let b = store.edit(id) { try $0.collect([second]) }
        let (firstRows, secondRows) = try await (a, b)
        let reopened = try ShelfStore(url: url)
        #expect(Set(reopened.visible()[0].entries.map(\.id)) == Set(firstRows + secondRows))
        #expect(store.visible() == reopened.visible())
    }

    @Test func corruptAndFutureDocumentsAreNeverReplacedWithEmptyShelves() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ShelfStore(url: url)
        let id = try #require(store.visible().first?.id)
        try await store.edit(id) { try $0.collect([file("a")]) }
        var data = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var shelves = try #require(data["shelves"] as? [[String: Any]])
        let entries = try #require(shelves[0]["entries"] as? [[String: Any]])
        var duplicate = entries[0]
        duplicate["id"] = UUID().uuidString
        shelves[0]["entries"] = entries + [duplicate]
        data["shelves"] = shelves
        let invalid = try JSONSerialization.data(withJSONObject: data)
        try invalid.write(to: url)
        #expect(throws: ShelfStore.Failure.invalidShelf) { try ShelfStore(url: url) }
        #expect(try Data(contentsOf: url) == invalid)
        let future = Data(#"{"version":42,"shelves":[]}"#.utf8)
        try future.write(to: url)
        #expect(throws: ShelfStore.Failure.unsupportedVersion) { try ShelfStore(url: url) }
        #expect(try Data(contentsOf: url) == future)
    }
}

extension ShelfStoreTests {
    @Test func sameNameReplacementStaysDistinctAndClearingPreservesBothFiles() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await LocalBrowserFixture.withBrowser(files: ["Cover.png"]) { browser, directory in
            let path = directory.appending(path: "Cover.png")
            let moved = directory.appending(path: "subfolder/Cover.png")
            try Data("original".utf8).write(to: path)
            let original = try #require(browser.visibleItems.first { $0.name == "Cover.png" }?.resource)
            let store = try ShelfStore(url: url)
            let id = try #require(store.visible().first?.id)
            let row = try #require(try await store.edit(id) { try $0.collect([original]) }.first)

            try FileManager.default.moveItem(at: path, to: moved)
            try Data("replacement".utf8).write(to: path)
            browser.retryLoad()
            await browser.loadPending()
            let replacement = try #require(browser.visibleItems.first { $0.name == "Cover.png" }?.resource)
            #expect(original.id != replacement.id)
            try await store.edit(id) { shelf in
                #expect(try shelf.resolve(row, current: replacement) == nil)
                try shelf.collect([replacement])
            }

            let reopened = try ShelfStore(url: url)
            let snapshot = try #require(reopened.visible().first)
            #expect(snapshot.entries.map(\.name) == ["Cover.png", "Cover.png"])
            #expect(snapshot.entries.map(\.problem) == [.changed, nil])
            #expect(snapshot.entries.map(\.source.reference.id) == [original.id, replacement.id])
            try await reopened.edit(id) { $0.clear() }
            #expect(try ShelfStore(url: url).visible().first?.entries.isEmpty == true)
            #expect(snapshot.entries.count == 2)
            #expect(try Data(contentsOf: moved) == Data("original".utf8))
            #expect(try Data(contentsOf: path) == Data("replacement".utf8))
        }
    }
}
