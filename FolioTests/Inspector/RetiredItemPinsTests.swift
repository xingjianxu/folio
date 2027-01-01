import CryptoKit
import Foundation
import Testing
@testable import Folio

@MainActor
struct RetiredItemPinsTests {
    @Test func upgradeClearsDirectoryAndAllCollectionPinsWithoutChangingOtherData() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let context = FolioContext(dataDirectory: root)
        let directoryPins = root.appending(path: "manual-order.json")
        let favorites = root.appending(path: "favorites.json")
        let file = root.appending(path: "original.txt")
        let saved = Data("saved content".utf8)
        try saved.write(to: file)
        let store = try FavoriteStore(url: favorites)
        try store.add(Favorite(.group, name: "保留此组"))
        let originalFavorites = try Data(contentsOf: favorites)
        try Data(#"{"version":1,"scopes":{"dir:local:one":{"entries":{"lost":{"isPinned":true}}},"dir:external:two":{"mode":"manual","entries":{"z":{"isPinned":true,"manualOrder":1}}}}}"#.utf8)
            .write(to: directoryPins)

        let databaseURL = root.appending(path: "library.sqlite3")
        let database = try CatalogDatabase(databaseURL)
        try database.execute("CREATE TABLE library (name TEXT PRIMARY KEY, value BLOB NOT NULL)")
        let workspace = UUID()
        let albums = [
            Album(record: .with { $0.id = "global"; $0.name = "Global" }, manual: ["c", "a"], excluded: ["b"]),
            Album(record: .with {
                $0.id = "private"
                $0.name = "Private"
                $0.parentID = "global"
                $0.predicateJson = #"{"version":1,"predicate":{"op":"name","mode":"contains","value":"txt"}}"#
            }, workspace: workspace.uuidString, manual: ["a", "c"], excluded: ["d"])
        ]
        var rows = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(albums)) as? [[String: Any]])
        for index in rows.indices { rows[index]["pinned"] = ["lost", "a"] }
        let legacy = try JSONSerialization.data(withJSONObject: rows)
        try database.execute("INSERT INTO library VALUES ('albums', ?)", [.blob(legacy)])

        try database.execute("""
            CREATE TRIGGER block_album_cleanup BEFORE UPDATE ON library WHEN OLD.name = 'albums'
            BEGIN SELECT RAISE(ABORT, 'test write failure'); END
            """)
        #expect(await context.information.retireItemPins().count == 1)
        #expect(try persistedAlbums(database) == legacy)
        #expect(!FileManager.default.fileExists(atPath: directoryPins.path))
        try database.execute("DROP TRIGGER block_album_cleanup")
        #expect(await context.information.retireItemPins().isEmpty)
        #expect(try Data(contentsOf: file) == saved)
        #expect(try Data(contentsOf: favorites) == originalFavorites)
        let cleaned = try persistedAlbums(database)
        #expect(try JSONDecoder().decode([Album].self, from: cleaned) == albums)
        #expect(!String(decoding: cleaned, as: UTF8.self).contains("\"pinned\""))

        let reopened = FolioContext(dataDirectory: root)
        #expect(await reopened.information.retireItemPins().isEmpty)
        #expect(try persistedAlbums(database) == cleaned)
        let privateAlbum = try await reopened.information.collection("private")
        #expect(privateAlbum.members.map(\.folioID) == ["a", "c"])
    }

    @Test func invalidDirectoryStoreIsPreservedAndCleanupCanRetry() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let context = FolioContext(dataDirectory: root)
        let url = root.appending(path: "manual-order.json")
        let invalid = Data(#"{"version":2,"scopes":{}}"#.utf8)
        try invalid.write(to: url)
        #expect(await context.information.retireItemPins().count == 1)
        #expect(try Data(contentsOf: url) == invalid)
        try Data(#"{"version":1,"scopes":{"dir:old":{"entries":{"file":{"isPinned":true}}}}}"#.utf8).write(to: url)
        #expect(await context.information.retireItemPins().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func legacyBackupRestoresCollectionButCannotRecreateItemPins() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let context = FolioContext(dataDirectory: root)
        let backup = LibraryBackup(context: context)
        let file = root.appending(path: "Legacy.ndjson")
        let payload = Data("""
        {"record":"manifest","format":"folio-native-library","version":1,"instance_id":"\(context.instanceID)","created_ms":1,"categories":["collections"]}
        {"table":"collections","id":"legacy","value":{"collection":{"_0":{"record":{"id":"legacy","name":"Retained"},"manual":[],"excluded":["gone"],"pinned":["gone"]}}}}
        """.utf8) + Data([10])
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let original = payload + Data("{\"record\":\"end\",\"rowCount\":1,\"sha256\":\"\(digest)\"}\n".utf8)
        try original.write(to: file)
        let archive = try LibraryBackupArchive(copying: file)
        let preview = try await backup.preview(archive, categories: [.collections])
        let report = try await backup.confirm(archive, categories: [.collections], preview: preview)
        #expect(report.applied && report.categories.first?.inserted == 1)
        let database = try CatalogDatabase(root.appending(path: "library.sqlite3"))
        let stored = try persistedAlbums(database)
        #expect(!String(decoding: stored, as: UTF8.self).contains("\"pinned\""))
        #expect(try JSONDecoder().decode([Album].self, from: stored).first?.excluded == ["gone"])
        let exported = root.appending(path: "New.ndjson")
        try await backup.export([.collections], to: exported)
        #expect(try !String(contentsOf: exported, encoding: .utf8).contains("\"pinned\""))
        #expect(try Data(contentsOf: file) == original)
    }

    private func persistedAlbums(_ database: CatalogDatabase) throws -> Data {
        var payload: Data?
        try database.execute("SELECT value FROM library WHERE name = 'albums'") { row in
            payload = try CatalogDatabase.data(row, 0)
        }
        return try #require(payload)
    }
}
