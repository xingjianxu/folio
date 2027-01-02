import Foundation
import SQLite3
import Testing
@testable import Folio

@MainActor
struct FileInformationTests {
    @Test func inspectorAttributesIsPureReadOnlyAndPatchLazilyIdentifiesWithConflictDetection() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "info-ro-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        do {
            let folder = root.appending(path: "files")
            let dataDir = root.appending(path: "data")
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let alphaURL = folder.appending(path: "alpha.txt")
            let betaURL = folder.appending(path: "beta.txt")
            try Data("alpha".utf8).write(to: alphaURL)
            try Data("beta".utf8).write(to: betaURL)

            let context = FolioContext(dataDirectory: dataDir, initialDirectory: folder)
            let info = context.information
            _ = try await info.copySettings()
            let db = try CatalogDatabase(dataDir.appending(path: "library.sqlite3"))
            try db.execute("""
                CREATE TRIGGER fail_file_insert BEFORE INSERT ON files
                BEGIN SELECT RAISE(ABORT, 'unexpected files write'); END
                """, cache: false)
            try db.execute("""
                CREATE TRIGGER fail_library_update BEFORE UPDATE ON library
                BEGIN SELECT RAISE(ABORT, 'unexpected library write'); END
                """, cache: false)

            let alpha = try LocalFiles.resource(at: alphaURL, source: context.source)
            let beta = try LocalFiles.resource(at: betaURL, source: context.source)
            let repoA = LocalAttributeRepository(context: context)
            let repoB = LocalAttributeRepository(context: context)
            let sessionA = AttributeSession(repository: repoA)
            let sessionB = AttributeSession(repository: repoB)

            let revBefore = await info.revision
            _ = try await repoA.load([alpha], projectScope: nil)
            #expect(await info.catalog.files.isEmpty)
            #expect(await info.revision == revBefore)
            #expect(repoA.folioID(forItemKey: alpha.id.objectID) == nil)
            #expect(repoA.hasLoadedItem(forKey: alpha.id.objectID))

            try db.execute("DROP TRIGGER fail_file_insert", cache: false)
            try db.execute("DROP TRIGGER fail_library_update", cache: false)

            #expect(await sessionA.applyField("rating", value: .rating(4), to: [alpha.id.objectID]))
            #expect(await info.catalog.files.count == 1)
            #expect(await info.revision == revBefore + 1)
            let alphaID = try #require(repoA.folioID(forItemKey: alpha.id.objectID))
            #expect(await info.catalog.files[alphaID]?.field("rating")?.value == .rating(4))

            // Concurrent edits on an untracked file trigger conflict instead of clobbering.
            _ = try await repoA.load([beta], projectScope: nil)
            _ = try await repoB.load([beta], projectScope: nil)
            #expect(repoA.folioID(forItemKey: beta.id.objectID) == nil)
            #expect(repoB.folioID(forItemKey: beta.id.objectID) == nil)
            #expect(await sessionA.applyField("rating", value: .rating(5), to: [beta.id.objectID]))
            #expect(await !sessionB.applyField("rating", value: .rating(2), to: [beta.id.objectID]))
            #expect(sessionB.conflict(for: "rating", itemKeys: [beta.id.objectID])?.latestValues[beta.id.objectID] == .some(.rating(5)))
            #expect(repoB.folioID(forItemKey: beta.id.objectID) == repoA.folioID(forItemKey: beta.id.objectID))
        }
    }

    @Test func catalogDatabaseUsesNormalSynchronousCachesStatementsAndMaintainsResourceIndex() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "db-opt-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try CatalogDatabase(root.appending(path: "test.sqlite3"))
        var syncMode: Int64 = -1
        try db.execute("PRAGMA synchronous", cache: false) { syncMode = sqlite3_column_int64($0, 0) }
        // SQLite NORMAL = 1.
        #expect(syncMode == 1)

        try db.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, val BLOB)", cache: false)
        try db.execute("INSERT INTO items VALUES (?, ?)", [.integer(1), .blob(Data())])
        try db.execute("INSERT INTO items VALUES (?, ?)", [.integer(2), .blob(Data("ok".utf8))])
        #expect(db.statementCacheHits == 1)
        #expect(db.cachedStatementCount == 1)

        try db.execute("INSERT INTO items VALUES (?, ?)", [.integer(3), .null])
        var emptyBlob: Data?
        try db.execute("SELECT val FROM items WHERE id = ?", [.integer(1)]) {
            emptyBlob = CatalogDatabase.optionalData($0, 0)
        }
        #expect(emptyBlob == Data())
        var nullBlob: Data? = Data([1])
        var nullText: String? = "non-nil"
        try db.execute("SELECT val FROM items WHERE id = ?", [.integer(3)]) { row in
            nullBlob = CatalogDatabase.optionalData(row, 0)
            nullText = CatalogDatabase.optionalString(row, 0)
            #expect(throws: InformationError.self) {
                _ = try CatalogDatabase.string(row, 0)
            }
            #expect(throws: InformationError.self) {
                _ = try CatalogDatabase.data(row, 0)
            }
        }
        #expect(nullBlob == nil)
        #expect(nullText == nil)

        var catalog = Catalog()
        let src = FolioSourceKey.with { $0.instanceID = "i"; $0.sourceID = "s" }
        let r1 = FolioResource.with { $0.id.source = src; $0.id.objectID = "o1"; $0.displayName = "a" }
        let r2 = FolioResource.with { $0.id.source = src; $0.id.objectID = "o2"; $0.displayName = "b" }
        let k1 = catalog.identify(r1)
        #expect(catalog.folioID(for: r1.id) == k1)
        catalog.update(k1, to: r2)
        #expect(catalog.folioID(for: r1.id) == nil)
        #expect(catalog.folioID(for: r2.id) == k1)
    }

    @Test(.timeLimit(.minutes(1)))
    func heavyRelinkFingerprintAndIndexScanDoNotBlockInspectorReads() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "io-conc-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        do {
            let folder = root.appending(path: "folder")
            let scanDir = root.appending(path: "scan")
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.createDirectory(at: scanDir, withIntermediateDirectories: true)
            let bigURL = folder.appending(path: "large.bin")
            let missingURL = folder.appending(path: "missing.bin")
            let inspectURL = folder.appending(path: "inspect.txt")
            let chunk = Data(repeating: 0x5A, count: 1 << 20)
            files.createFile(atPath: bigURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: bigURL)
            for _ in 0..<64 { try handle.write(contentsOf: chunk) }
            try handle.close()
            try Data("small".utf8).write(to: missingURL)
            try Data("inspect".utf8).write(to: inspectURL)
            for i in 0..<120 {
                try Data("doc-\(i) searchable content".utf8).write(to: scanDir.appending(path: "f\(i).txt"))
            }

            let context = FolioContext(dataDirectory: root.appending(path: "data"), initialDirectory: folder)
            let info = context.information
            let missing = try LocalFiles.resource(at: missingURL, source: context.source)
            let inspectFile = try LocalFiles.resource(at: inspectURL, source: context.source)
            let missingID = try await info.change { @Sendable state in state.identify(missing) }
            try files.removeItem(at: missingURL)

            var scope = FolioIndexSettingsSetScope()
            scope.path = LocalFiles.path(of: scanDir)
            scope.level = .l3
            scope.confirmedContent = true
            _ = try await info.updateIndex(.setScope(scope))

            let client = InspectorRelinkClient(context: context, source: context.source)
            let pending = try #require(try await client.list(folioID: missingID).records.first)
            let location = try client.location(for: bigURL, kind: .file)

            let hashTask = Task {
                try await client.inspect(location, for: pending, fingerprint: true)
            }
            // Inspector read must succeed immediately while hashing and indexing run in background.
            let snapshot = try await info.attributes([inspectFile], project: nil)
            #expect(snapshot.resources[inspectFile.id.objectID] != nil)
            let candidate = try await hashTask.value
            #expect(candidate.hints.hasContentSha256)
            #expect(candidate.hints.contentSha256.count == 32)
            let activeScan = await info.scan
            _ = try await info.updateIndex(.paused(true))
            await activeScan?.value
        }
    }
}
