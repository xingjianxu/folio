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
}
