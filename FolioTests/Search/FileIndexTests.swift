import Foundation
import SQLite3
import Testing
@testable import Folio

@MainActor
struct FileIndexTests {
    private func waitCompleted(_ store: FileInformation, path: Data) async throws {
        for _ in 0..<200 {
            let settings = try await store.indexSettings()
            if settings.scopes.first(where: { $0.path == path })?.progress.state == .completed {
                return
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        Issue.record("Timed out waiting for index completion")
    }

    private func docs(in dbURL: URL) throws -> [String: Int64] {
        let db = try CatalogDatabase(dbURL, readOnly: true)
        var result: [String: Int64] = [:]
        try db.execute("SELECT id, path FROM docs") { row in
            let id = sqlite3_column_int64(row, 0)
            if let data = CatalogDatabase.optionalData(row, 1) {
                result[String(decoding: data, as: UTF8.self)] = id
            }
        }
        return result
    }

    @Test func updatingOneScopeOrExclusionPreservesOtherIndexedScopes() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "idx-keep-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        let scopeA = root.appending(path: "A")
        let scopeB = root.appending(path: "B")
        try files.createDirectory(at: scopeA, withIntermediateDirectories: true)
        try files.createDirectory(at: scopeB, withIntermediateDirectories: true)
        let keepA = scopeA.appending(path: "keepA.txt")
        let dropA = scopeA.appending(path: "dropA.txt")
        let keepB = scopeB.appending(path: "keepB.txt")
        try Data("alpha content".utf8).write(to: keepA)
        try Data("excluded content".utf8).write(to: dropA)
        try Data("beta content".utf8).write(to: keepB)

        let dataDir = root.appending(path: "data")
        let context = FolioContext(dataDirectory: dataDir)
        let store = context.information
        let dbURL = dataDir.appending(path: "index.sqlite3")

        var editA = FolioIndexSettingsSetScope()
        editA.path = LocalFiles.path(of: scopeA)
        editA.level = .l3
        editA.confirmedContent = true
        _ = try await store.updateIndex(.setScope(editA))
        try await waitCompleted(store, path: editA.path)
        let beforeAdd = try docs(in: dbURL)
        let keepAID = try #require(beforeAdd[keepA.path])

        var editB = FolioIndexSettingsSetScope()
        editB.path = LocalFiles.path(of: scopeB)
        editB.level = .l1
        _ = try await store.updateIndex(.setScope(editB))
        try await waitCompleted(store, path: editB.path)
        let afterAdd = try docs(in: dbURL)
        #expect(afterAdd[keepA.path] == keepAID)
        let keepBID = try #require(afterAdd[keepB.path])

        var exclusion = FolioIndexSettingsExclusion()
        exclusion.scopePath = editA.path
        exclusion.path = LocalFiles.path(of: dropA)
        _ = try await store.updateIndex(.addExclusion(exclusion))
        let afterExclude = try docs(in: dbURL)
        #expect(afterExclude[dropA.path] == nil)
        #expect(afterExclude[keepA.path] == keepAID)
        #expect(afterExclude[keepB.path] == keepBID)

        var removeA = FolioIndexSettingsRemoveScope()
        removeA.path = editA.path
        removeA.confirmedContent = true
        _ = try await store.updateIndex(.removeScope(removeA))
        let afterRemove = try docs(in: dbURL)
        #expect(afterRemove[keepA.path] == nil)
        #expect(afterRemove[keepB.path] == keepBID)
    }

    @Test func changingScopeLevelPrunesOnlyChangedScopeAndUpdatesModifiedFiles() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "idx-mod-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        let scopeA = root.appending(path: "A")
        let scopeB = root.appending(path: "B")
        try files.createDirectory(at: scopeA, withIntermediateDirectories: true)
        try files.createDirectory(at: scopeB, withIntermediateDirectories: true)
        let fileA = scopeA.appending(path: "note.txt")
        let fileB = scopeB.appending(path: "other.txt")
        try Data("first version token".utf8).write(to: fileA)
        try Data("second folder token".utf8).write(to: fileB)

        let dataDir = root.appending(path: "data")
        let context = FolioContext(dataDirectory: dataDir)
        let store = context.information
        let dbURL = dataDir.appending(path: "index.sqlite3")

        var editA = FolioIndexSettingsSetScope()
        editA.path = LocalFiles.path(of: scopeA)
        editA.level = .l3
        editA.confirmedContent = true
        _ = try await store.updateIndex(.setScope(editA))
        try await waitCompleted(store, path: editA.path)

        var editB = FolioIndexSettingsSetScope()
        editB.path = LocalFiles.path(of: scopeB)
        editB.level = .l1
        _ = try await store.updateIndex(.setScope(editB))
        try await waitCompleted(store, path: editB.path)

        let initialDocs = try docs(in: dbURL)
        let initialAID = try #require(initialDocs[fileA.path])
        let initialBID = try #require(initialDocs[fileB.path])

        // Modify fileA so ON CONFLICT DO UPDATE fires; unseen cleanup must retain it.
        try Data("updated version marker99".utf8).write(to: fileA)
        let deadline = ContinuousClock.now + .seconds(5)
        var foundUpdated = false
        while ContinuousClock.now < deadline, !foundUpdated {
            var req = FolioSearchRequest()
            req.scope.source = context.source
            req.text.targets = [.content]
            req.text.text = "marker99"
            var hits: [FolioSearchResult] = []
            for try await batch in store.search(req) { hits += batch.results }
            if hits.count == 1 { foundUpdated = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(foundUpdated)
        let afterModifyDocs = try docs(in: dbURL)
        #expect(afterModifyDocs[fileA.path] == initialAID)
        #expect(afterModifyDocs[fileB.path] == initialBID)

        // Downgrade scopeA to L1: scopeB stays intact, scopeA content disappears.
        editA.level = .l1
        editA.confirmedContent = false
        _ = try await store.updateIndex(.setScope(editA))
        try await waitCompleted(store, path: editA.path)
        let afterDowngradeDocs = try docs(in: dbURL)
        #expect(afterDowngradeDocs[fileB.path] == initialBID)
        #expect(afterDowngradeDocs[fileA.path] != nil)
        var req = FolioSearchRequest()
        req.scope.source = context.source
        req.text.targets = [.content]
        req.text.text = "marker99"
        var hits: [FolioSearchResult] = []
        for try await batch in store.search(req) { hits += batch.results }
        #expect(hits.isEmpty)
    }

    @Test func migratesLegacyV1IndexDatabaseToV2() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "idx-v1-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "legacy")
        let dataDir = root.appending(path: "data")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let file = folder.appending(path: "migrated-doc.txt")
        try Data("LegacyContentToken".utf8).write(to: file)

        let dbURL = dataDir.appending(path: "index.sqlite3")
        do {
            let legacy = try CatalogDatabase(dbURL)
            try legacy.execute("CREATE TABLE docs (id INTEGER PRIMARY KEY, path BLOB UNIQUE, version TEXT, attrs BLOB)", cache: false)
            try legacy.execute("CREATE VIRTUAL TABLE terms USING fts5(media, body, tokenize='trigram')", cache: false)
            let version = try LocalFiles.version(at: file)
            try legacy.execute(
                "INSERT INTO docs(id, path, version, attrs) VALUES (1, ?, ?, ?)",
                [.blob(LocalFiles.path(of: file)), .text(version), .blob(Data("{}".utf8))]
            )
            try legacy.execute("INSERT INTO terms(rowid, media, body) VALUES (1, 'meta', 'LegacyContentToken')")
            try legacy.execute(
                "INSERT INTO docs(id, path, version, attrs) VALUES (2, ?, ?, ?)",
                [.blob(Data("\(folder.path)/null-terms.txt".utf8)), .text("0:0:0:0:0:0:0"), .null]
            )
        }

        let context = FolioContext(dataDirectory: dataDir)
        // Persist the existing v1 scope in library.sqlite3 to simulate upgrading an already-indexed library.
        do {
            let libraryDB = try CatalogDatabase(dataDir.appending(path: "library.sqlite3"))
            try libraryDB.execute("CREATE TABLE IF NOT EXISTS library (name TEXT PRIMARY KEY, value BLOB NOT NULL)", cache: false)
            var savedSettings = FolioIndexSettingsSnapshot()
            savedSettings.source = context.source
            savedSettings.online = true
            savedSettings.paused = true
            var savedScope = FolioIndexSettingsScope()
            savedScope.path = LocalFiles.path(of: folder)
            savedScope.level = .l3
            savedSettings.scopes = [savedScope]
            savedSettings.policy.writerThreads = 1
            savedSettings.policy.writerMemoryBytes = 64_000_000
            savedSettings.policy.cpuPercent = 50
            try libraryDB.execute(
                "INSERT OR REPLACE INTO library VALUES ('index', ?)",
                [.blob(try JSONEncoder().encode(savedSettings))]
            )
        }
        let store = context.information

        let stats = try await store.indexSettings()
        #expect(stats.indexedDocuments == 2)

        let reader = try CatalogDatabase(dbURL, readOnly: true)
        var userVersion: Int64 = 0
        try reader.execute("PRAGMA user_version", cache: false) { userVersion = sqlite3_column_int64($0, 0) }
        #expect(userVersion == 2)
        var storedName: String?
        try reader.execute("SELECT name FROM docs WHERE id = 1") { storedName = CatalogDatabase.optionalString($0, 0) }
        #expect(storedName == "migrated-doc.txt")

        var req = FolioSearchRequest()
        req.scope.source = context.source
        req.text.targets = [.content]
        req.text.text = "LegacyContentToken"
        var hits: [FolioSearchResult] = []
        for try await batch in store.search(req) { hits += batch.results }
        #expect(hits.map { $0.resource.displayName } == ["migrated-doc.txt"])

        var nameReq = FolioSearchRequest()
        nameReq.scope.source = context.source
        nameReq.text.targets = [.name]
        nameReq.text.text = "migrated-doc"
        var nameHits: [FolioSearchResult] = []
        for try await batch in store.search(nameReq) { nameHits += batch.results }
        #expect(nameHits.map { $0.resource.displayName } == ["migrated-doc.txt"])
    }
}
