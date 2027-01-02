import Foundation
import Testing
@testable import Folio

@MainActor
struct FileSearchTests {
    @Test func localSearchStreamsSourceAndContentHighlights() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "s\(UUID().uuidString.prefix(8))")
        let directory = root.appending(path: "fixtures")
        let dataDirectory = root.appending(path: "data")
        let included = directory.appending(path: "included")
        let excluded = directory.appending(path: "excluded")
        for child in [included, excluded] {
            try files.createDirectory(at: child, withIntermediateDirectories: true)
            try Data("🚀 年度报告已归档".utf8).write(to: child.appending(path: "report.md"))
        }
        defer { try? files.removeItem(at: root) }
        let context = FolioContext(dataDirectory: dataDirectory, initialDirectory: directory)
        let location = context.initialLocation
        let client = context.information
        try await verifyLiveTraversal(
            client: client,
            source: location.source,
            directory: directory,
            included: included,
            excluded: excluded
        )
        let initialSettings = try await client.indexSettings()
        #expect(initialSettings.scopes.isEmpty)
        #expect(!files.fileExists(atPath: dataDirectory.appending(path: "index").path))

        var scope = FolioIndexSettingsSetScope()
        scope.path = Data(directory.path.utf8)
        scope.level = .l3
        scope.confirmedContent = true
        _ = try await client.updateIndex(.setScope(scope))
        var complete = false
        for _ in 0..<140 {
            let settings = try await client.indexSettings()
            if settings.scopes.first?.progress.state == .completed {
                complete = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(complete)

        var request = FolioSearchRequest()
        request.scope.source = location.source
        request.scope.includePaths = [scope.path]
        request.scope.excludePaths = [Data(excluded.path.utf8)]
        request.text.text = "年度报告"
        request.text.targets = [.content]
        request.batchSize = 1

        var results: [FolioSearchResult] = []
        var batchCount = 0
        var finished = false
        for try await batch in client.search(request) {
            #expect(!finished)
            #expect(batch.source == location.source)
            batchCount += 1
            finished = batch.finished
            results.append(contentsOf: batch.results)
        }
        #expect(finished)
        #expect(batchCount > 1)
        let result = try #require(results.first)
        #expect(results.count == 1)
        #expect(result.resource.address.local.path == Data(included.appending(path: "report.md").path.utf8))
        #expect(result.resource.id.source == location.source)
        #expect(result.origin == .index)
        #expect(result.indexLevel == 3)
        #expect(result.matchAreas == [.content])
        let snippet = try #require(result.snippets.first)
        let highlight = try #require(snippet.highlights.first)
        let highlightedBytes = Array(snippet.text.utf8)[Int(highlight.byteStart)..<Int(highlight.byteEnd)]
        #expect(String(decoding: highlightedBytes, as: UTF8.self) == "年度报告")

        await verifyCancellation(client: client, request: request)
    }

    private nonisolated func verifyLiveTraversal(
        client: FileInformation,
        source: FolioSourceKey,
        directory: URL,
        included: URL,
        excluded: URL
    ) async throws {
        var request = FolioSearchRequest()
        request.scope.source = source
        request.scope.includePaths = [Data(directory.path.utf8), Data(included.path.utf8)]
        request.scope.excludePaths = [Data(excluded.path.utf8)]
        request.scope.traverseUnindexed = true
        request.text.text = "report"
        request.text.targets = [.name, .content]
        request.batchSize = 1

        var results: [FolioSearchResult] = []
        var examined: UInt64 = 0
        var finished = false
        for try await batch in client.search(request) {
            #expect(!finished)
            #expect(batch.source == source)
            #expect(batch.traversing)
            #expect(batch.traversalFailed == 0)
            #expect(batch.traversalExamined >= examined)
            examined = batch.traversalExamined
            finished = batch.finished
            results.append(contentsOf: batch.results)
        }
        #expect(finished)
        #expect(examined == 3)
        #expect(results.count == 1)
        let result = try #require(results.first)
        #expect(result.origin == .traversal)
        #expect(result.indexLevel == 0)
        #expect(result.matchAreas == [.name])
        #expect(result.snippets.isEmpty)
        #expect(result.resource.address.local.path == Data(included.appending(path: "report.md").path.utf8))
        await verifyCancellation(client: client, request: request)
    }

    private nonisolated func verifyCancellation(
        client: FileInformation,
        request: FolioSearchRequest
    ) async {
        let pending = Task {
            for try await _ in client.search(request) {
                try Task.checkCancellation()
            }
            try Task.checkCancellation()
        }
        pending.cancel()
        await #expect(throws: CancellationError.self) { try await pending.value }
    }
}

extension FileSearchTests {
    @Test func contentRequiresConsentAndExclusionsInvalidateIndexedTextImmediately() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "folder")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = folder.appending(path: "report.txt")
        try Data("a little secret".utf8).write(to: text)
        let data = root.appending(path: "catalog")
        let context = FolioContext(dataDirectory: data)
        let store = context.information
        var scope = FolioIndexSettingsSetScope()
        scope.path = LocalFiles.path(of: folder)
        scope.level = .l3
        await #expect(throws: InformationError.self) { try await store.updateIndex(.setScope(scope)) }
        scope.confirmedContent = true
        _ = try await store.updateIndex(.setScope(scope))
        for _ in 0..<100 {
            if try await store.indexSettings().scopes.first?.progress.state == .completed { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        func names() async throws -> [String] {
            var request = FolioSearchRequest()
            request.scope.source = context.source
            request.text.targets = [.content]
            request.text.text = "secret"
            var result = [String]()
            for try await batch in store.search(request) {
                result += batch.results.map { $0.resource.displayName }
            }
            return result
        }
        #expect(try await names() == ["report.txt"])
        _ = try await store.updateIndex(.paused(true))
        var exclusion = FolioIndexSettingsExclusion()
        exclusion.path = LocalFiles.path(of: text)
        _ = try await store.updateIndex(.addExclusion(exclusion))
        #expect(try await names().isEmpty)
        let reopened = FolioContext(dataDirectory: data)
        let settings = try await reopened.information.indexSettings()
        #expect(settings.paused)
        #expect(settings.exclusions == [exclusion])
        #expect(try String(contentsOf: text, encoding: .utf8) == "a little secret")
    }
}

extension FileSearchTests {
    @Test func changedIndexedContentRefreshesAndRegexHighlightsMatchedText() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "library")
        let nested = folder.appending(path: "nested")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appending(path: "notes.txt")
        let context = FolioContext(dataDirectory: root.appending(path: "data"))
        let store = context.information
        try Data("initial".utf8).write(to: file)
        var scope = FolioIndexSettingsSetScope()
        scope.level = .l3
        scope.confirmedContent = true
        scope.path = LocalFiles.path(of: folder)
        _ = try await store.updateIndex(.setScope(scope))
        for _ in 0..<100 {
            if try await store.indexSettings().scopes.first?.progress.state == .completed { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let content = String(repeating: "前缀", count: 200) + " Q37 订单"
        try Data(content.utf8).write(to: file)
        var search = FolioSearchRequest()
        search.scope.source = context.source
        search.text.targets = [.content]
        search.text.pattern = .regex
        search.text.text = #"Q\d+"#
        var matches: [FolioSearchResult] = []
        for _ in 0..<100 {
            for try await batch in store.search(search) { matches += batch.results }
            if !matches.isEmpty { break }
            try await Task.sleep(for: .milliseconds(60))
        }
        let snippet = try #require(matches.first?.snippets.first)
        let highlight = try #require(snippet.highlights.first)
        #expect(snippet.prefixEllipsis)
        let bytes = Array(snippet.text.utf8)[Int(highlight.byteStart)..<Int(highlight.byteEnd)]
        #expect(String(decoding: bytes, as: UTF8.self) == "Q37")
    }

    @Test func indexedSearchSkipsDiskAndJSONForUnmatchedRowsAndHandlesNullsAndLargeScale() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "large-search-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "indexed")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let targetFile = folder.appending(path: "needle-report.txt")
        let mediaFile = folder.appending(path: "poster-needle.png")
        let bodyText = "UniqueToken42 年度总结"
        try Data(bodyText.utf8).write(to: targetFile)
        try Data("png".utf8).write(to: mediaFile)
        let targetResource = try LocalFiles.resource(at: targetFile, source: FolioContext(dataDirectory: root.appending(path: "probe")).source)
        let dataDir = root.appending(path: "data")
        let context = FolioContext(dataDirectory: dataDir)
        let store = context.information
        let realTarget = try LocalFiles.resource(at: targetFile, source: context.source)
        let realTargetVersion = try LocalFiles.version(at: targetFile)
        let realMedia = try LocalFiles.resource(at: mediaFile, source: context.source)
        let realMediaVersion = try LocalFiles.version(at: mediaFile)
        _ = targetResource

        var scope = FolioIndexSettingsSetScope()
        scope.path = LocalFiles.path(of: folder)
        scope.level = .l3
        scope.confirmedContent = true
        _ = try await store.updateIndex(.paused(true))
        _ = try await store.updateIndex(.setScope(scope))

        let dbURL = dataDir.appending(path: "index.sqlite3")
        let db = try CatalogDatabase(dbURL)
        try db.execute("CREATE TABLE IF NOT EXISTS docs (id INTEGER PRIMARY KEY, path BLOB UNIQUE, name TEXT, version TEXT, attrs BLOB)", cache: false)
        try db.execute("CREATE INDEX IF NOT EXISTS idx_docs_name ON docs(name COLLATE NOCASE)", cache: false)
        try db.execute("CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(name, path, media, body, tokenize='trigram')", cache: false)
        try db.execute("PRAGMA user_version = 2", cache: false)
        let encoder = JSONEncoder()
        let mediaAttrs = try encoder.encode(["media.width": 2560.0])
        try db.transaction {
            for i in 0..<10_000 {
                let name = "filler-\(i).txt"
                let pathText = "\(folder.path)/\(name)"
                let path = Data(pathText.utf8)
                try db.execute(
                    "INSERT INTO docs(path, name, version, attrs) VALUES (?, ?, ?, ?)",
                    [.blob(path), .text(name), .text("0:0:0:0:0:0:0"), .blob(Data("{}".utf8))]
                )
                try db.execute(
                    "INSERT INTO terms(rowid, name, path, media, body) VALUES (?, ?, ?, ?, ?)",
                    [.integer(Int64(i + 1)), .text(name), .text(pathText), .text(""), .text("ordinary text")]
                )
            }
            let targetPath = LocalFiles.path(of: targetFile)
            let targetPathText = String(decoding: targetPath, as: UTF8.self)
            try db.execute(
                "INSERT INTO docs(id, path, name, version, attrs) VALUES (?, ?, ?, ?, ?)",
                [.integer(10_001), .blob(targetPath), .text(realTarget.displayName), .text(realTargetVersion), .blob(Data("{}".utf8))]
            )
            try db.execute(
                "INSERT INTO terms(rowid, name, path, media, body) VALUES (?, ?, ?, ?, ?)",
                [.integer(10_001), .text(realTarget.displayName), .text(targetPathText), .text("AuthorNeedle"), .text(bodyText)]
            )
            let mediaPath = LocalFiles.path(of: mediaFile)
            let mediaPathText = String(decoding: mediaPath, as: UTF8.self)
            try db.execute(
                "INSERT INTO docs(id, path, name, version, attrs) VALUES (?, ?, ?, ?, ?)",
                [.integer(10_002), .blob(mediaPath), .text(realMedia.displayName), .text(realMediaVersion), .blob(mediaAttrs)]
            )
            try db.execute(
                "INSERT INTO terms(rowid, name, path, media, body) VALUES (?, ?, ?, ?, ?)",
                [.integer(10_002), .text(realMedia.displayName), .text(mediaPathText), .text("CameraX"), .text("")]
            )
            // SQL NULL boundary rows must never crash search.
            try db.execute(
                "INSERT INTO docs(id, path, name, version, attrs) VALUES (?, ?, ?, ?, ?)",
                [.integer(10_003), .null, .null, .null, .null]
            )
            try db.execute(
                "INSERT INTO docs(id, path, name, version, attrs) VALUES (?, ?, ?, ?, ?)",
                [.integer(10_004), .blob(Data("\(folder.path)/null-row.txt".utf8)), .null, .null, .null]
            )
            try db.execute(
                "INSERT INTO terms(rowid, name, path, media, body) VALUES (?, ?, ?, ?, ?)",
                [.integer(10_004), .null, .null, .null, .null]
            )
        }

        final class DiskProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var paths: [String] = []
            func record(_ url: URL) {
                lock.lock()
                paths.append(url.lastPathComponent)
                lock.unlock()
            }
            var snapshot: [String] {
                lock.lock()
                defer { lock.unlock() }
                return paths
            }
        }

        let probe = DiskProbe()
        let diskAccess = SearchDiskAccess(
            version: { url in
                probe.record(url)
                return try LocalFiles.version(at: url)
            },
            resource: { url, source in
                try LocalFiles.resource(at: url, source: source)
            }
        )

        var nameRequest = FolioSearchRequest()
        nameRequest.scope.source = context.source
        nameRequest.scope.includePaths = [scope.path]
        nameRequest.text.targets = [.name]
        nameRequest.text.pattern = .contains
        nameRequest.text.text = "needle"

        var nameHits: [FolioSearchResult] = []
        for try await batch in store.search(nameRequest, diskAccess: diskAccess) {
            nameHits += batch.results
        }
        #expect(Set(nameHits.map { $0.resource.displayName }) == ["needle-report.txt", "poster-needle.png"])
        #expect(Set(probe.snapshot) == ["needle-report.txt", "poster-needle.png"])

        var contentRequest = FolioSearchRequest()
        contentRequest.scope.source = context.source
        contentRequest.scope.includePaths = [scope.path]
        contentRequest.text.targets = [.content]
        contentRequest.text.pattern = .contains
        contentRequest.text.text = "UniqueToken42"
        var contentHits: [FolioSearchResult] = []
        for try await batch in store.search(contentRequest) {
            contentHits += batch.results
        }
        #expect(contentHits.map { $0.resource.displayName } == ["needle-report.txt"])
        #expect(contentHits.first?.snippets.first?.parts.contains(where: { $0.highlighted && $0.text == "UniqueToken42" }) == true)

        var mediaRequest = FolioSearchRequest()
        mediaRequest.scope.source = context.source
        mediaRequest.scope.includePaths = [scope.path]
        mediaRequest.text.targets = [.media]
        mediaRequest.text.pattern = .contains
        mediaRequest.text.text = "CameraX"
        mediaRequest.predicate = .all([
            .attribute(fieldKey: "media.width", comparison: .gte, value: .number(1920, type: "number"))
        ])
        var mediaHits: [FolioSearchResult] = []
        for try await batch in store.search(mediaRequest) {
            mediaHits += batch.results
        }
        #expect(mediaHits.map { $0.resource.displayName } == ["poster-needle.png"])
        #expect(mediaHits.first?.matchAreas == [.media, .conditions])

        // Cancellation returns promptly on a large index.
        let cancelled = Task {
            var all = FolioSearchRequest()
            all.scope.source = context.source
            all.scope.includePaths = [scope.path]
            all.text.targets = [.name]
            all.text.pattern = .contains
            all.text.text = "filler"
            for try await _ in store.search(all) {
                try Task.checkCancellation()
            }
            try Task.checkCancellation()
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func localTextMatchPrecomputesFoldingAndSupportsPinyinAndTypedPredicate() throws {
        let pinyin = try LocalTextMatch("ndbg", mode: "fuzzy")
        #expect(pinyin.matches("年度报告.md"))
        #expect(!pinyin.matches("设计说明.md"))

        let cjk = try LocalTextMatch("报告", mode: "fuzzy")
        #expect(cjk.matches("2027年度报告.md"))
        #expect(!cjk.matches("design.md"))

        let predicate: SearchPredicate = .all([
            .textPredicate(.path, mode: .startsWith, value: "/Pictures/Year/", caseSensitive: true),
            .any([
                .attribute(fieldKey: "rating", comparison: .eq, value: .number(3, type: "rating")),
                .attribute(fieldKey: "approved", comparison: .eq, value: .bool(true, type: "boolean")),
                .size(comparison: .gte, bytes: 1024),
                .time(field: .modified, comparison: .atOrAfter, epochMS: 1_700_000_000_000),
                .tag(by: .nameOrAlias, value: "精选", includeDescendants: true)
            ]),
            .not(.list(field: .extension, oneOf: ["tmp"]))
        ])
        let encoded = try predicate.encoded()
        #expect(encoded.contains(#"\/Pictures\/Year\/"#))
        let decoded = try SearchPredicate.decode(from: encoded)
        #expect(decoded == predicate)
        #expect(throws: InformationError.self) {
            _ = try SearchPredicate.decode(from: #"{"version":1,"predicate":{"op":"and","items":[]}}"#)
        }
        #expect(throws: InformationError.self) {
            _ = try SearchPredicate.decode(from: #"{"version":2,"predicate":{"op":"name","mode":"contains","value":"a"}}"#)
        }
    }
}
