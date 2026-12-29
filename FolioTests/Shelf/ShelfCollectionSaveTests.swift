import Foundation
import Testing
@testable import Folio

@MainActor
struct ShelfCollectionSaveTests {
    @Test func savesManualOrderAndRejectsMixedOrChangedReferencesInLocalLibrary() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "s\(UUID().uuidString.prefix(8))")
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let alpha = initial.appending(path: "Alpha.txt")
        let zulu = initial.appending(path: "Zulu.txt")
        try Data("first original".utf8).write(to: alpha)
        try Data("second original".utf8).write(to: zulu)
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let key = context.source
        let localFiles = LocalDirectorySource(context: context)
        let browser = BrowserState(client: localFiles)
        await browser.loadPending()
        let items = try #require(browser.directory).items
        let first = try #require(items.first { $0.name == "Alpha.txt" }?.resource)
        let second = try #require(items.first { $0.name == "Zulu.txt" }?.resource)
        let workspace = UUID()
        var shelf = SavedShelf(name: "Review", spaceID: workspace)
        let rows = try shelf.collect([first, second])
        try shelf.reorder(rows[1], before: rows[0])
        let save = ShelfCollectionSave(shelf: shelf, source: key)

        var other = second
        let foreignKey = key.instanceID.hasPrefix("a") ? "b" : "a"
        other.id.source.instanceID = String(repeating: foreignKey, count: 32)
        var mixed = SavedShelf(name: "Mixed")
        try mixed.collect([first, other])
        let mixedSave = ShelfCollectionSave(shelf: mixed, source: key)
        await #expect(throws: DirectoryFailure.self) {
            try await mixedSave.save(named: mixed.name, using: localFiles) { mixed }
        }
        #expect(ShelfCollectionSave.unavailableReason(mixed, source: key)?.contains("不同资料库") == true)
        await #expect(throws: DirectoryFailure.self) {
            try await localFiles.collections.create(name: mixed.name, workspaceID: nil, from: mixed.entries.map(\.source))
        }
        #expect(try await localFiles.collections.list(workspaceID: workspace).isEmpty)
        #expect(try await localFiles.actions.listJobs(activeOnly: false).isEmpty)

        let receipt = try await save.save(named: shelf.name, using: localFiles) { shelf }
        shelf.clear()
        #expect(shelf.entries.isEmpty)
        #expect(try await localFiles.collections.get(receipt.id).members.map(\.name) == ["Zulu.txt", "Alpha.txt"])
        #expect(try await localFiles.collections.list(workspaceID: workspace).map(\.id) == [receipt.id])
        #expect(try await localFiles.collections.list(workspaceID: UUID()).isEmpty)
        #expect(browser.openCollection(id: receipt.id))
        await browser.loadPending()
        #expect(browser.sortedItems.map(\.name) == ["Zulu.txt", "Alpha.txt"])
        #expect(try Data(contentsOf: alpha) == Data("first original".utf8))
        #expect(try Data(contentsOf: zulu) == Data("second original".utf8))
        await #expect(throws: DirectoryFailure.self) {
            try await save.save(named: "Old draft", using: localFiles) { shelf }
        }

        try files.moveItem(at: alpha, to: root.appending(path: "moved"))
        try Data("replacement".utf8).write(to: alpha)
        await #expect(throws: ActionFailure.self) {
            try await save.save(named: "Changed", using: localFiles) { save.shelf }
        }
        await #expect(throws: DirectoryFailure.self) {
            try await localFiles.collections.create(name: "Stale", workspaceID: workspace, from: save.shelf.entries.map(\.source))
        }
        #expect(try await localFiles.collections.list(workspaceID: workspace).map(\.id) == [receipt.id])
        #expect(try await localFiles.actions.listJobs(activeOnly: false).isEmpty)
        #expect(try Data(contentsOf: alpha) == Data("replacement".utf8))
        #expect(try Data(contentsOf: root.appending(path: "moved")) == Data("first original".utf8))
    }
}
