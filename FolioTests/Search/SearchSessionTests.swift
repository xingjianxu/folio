import Foundation
import Testing
@testable import Folio

@MainActor
struct SearchSessionTests {
    @Test func editsCancellationAndOfflineInvalidateOldBatches() async throws {
        let service = DeferredSearch()
        var draft = SearchDraft()
        draft.scope = .indexedSource
        draft.text = "first"
        let model = SearchSession(draft: draft, source: service.source, currentPath: nil,
                                  delay: .zero, stream: service.stream)
        defer { model.stop() }
        model.start(available: true)
        try await waitUntil { service.waiting["first"] != nil }
        model.draft.text = "second"
        #expect(model.hits.isEmpty)
        try await waitUntil { service.waiting["second"] != nil }
        service.reply("second", batches: [service.batch(name: "Second"), service.batch(name: "Second", finished: true)])
        try await waitUntil { model.phase == .complete }
        service.reply("first", batches: [service.batch(name: "Old", finished: true)])
        try await waitUntil { service.finished.contains("first") }
        #expect(model.hits.map(\.id) == ["Second"])
        #expect(model.phase == .complete)

        model.draft.text = "cancelled"
        try await waitUntil { service.waiting["cancelled"] != nil }
        model.cancel()
        service.reply("cancelled", batches: [service.batch(name: "Cancelled", finished: true)])
        try await waitUntil { service.finished.contains("cancelled") }
        #expect(model.hits.isEmpty)
        #expect(model.phase == .cancelled)

        model.draft.text = "offline"
        try await waitUntil { service.waiting["offline"] != nil }
        service.reply("offline", batches: [service.batch(name: "Vanished")],
                      error: SearchProblem.offline)
        try await waitUntil { model.phase == .offline }
        #expect(model.hits.isEmpty)
    }

    @Test func nativeScopeAndBooleanRuleHaveTheSamePathBoundary() throws {
        var draft = SearchDraft()
        draft.scope = .locations
        draft.includedPaths = "/Pictures/Year/\n/Pictures/Favorites"
        draft.excludedPaths = "/Pictures/Year/Private/"
        draft.traverse = true
        draft.target = .name
        draft.pattern = .wildcard
        draft.text = "*.png"
        draft.caseSensitive = true

        var name = SearchCriterion()
        name.field = .name
        name.value = "winter"
        var rating = SearchCriterion()
        rating.field = .rating
        rating.value = "3"
        var group = SearchConditionGroup()
        group.combination = .any
        group.criteria = [name, rating]
        draft.groups = [group]

        let request = try draft.makeRequest(source: DeferredSearch().source, currentPath: nil)
        #expect(request.scope.includePaths == [Data("/Pictures/Year".utf8), Data("/Pictures/Favorites".utf8)])
        #expect(request.scope.excludePaths == [Data("/Pictures/Year/Private".utf8)])
        #expect(request.scope.traverseUnindexed)
        #expect(request.text.pattern == .wildcard)
        #expect(request.text.caseSensitive)
        #expect(request.predicateJson.isEmpty)
        if case .any(let items)? = request.predicate {
            #expect(items.count == 2)
        } else {
            Issue.record("Expected strongly typed OR predicate on SearchRequest")
        }
        let rule = try draft.collectionRule(currentPath: nil)
        #expect(rule.contains(#""mode":"wildcard""#))
        #expect(rule.contains(#""mode":"starts_with","op":"path","value":"\/Pictures\/Year\/""#))
        #expect(rule.contains(#""op":"not""#))
        draft.target = .content
        #expect(throws: SearchProblem.self) { try draft.collectionRule(currentPath: nil) }
        draft.target = .name
        draft.scope = .currentFolder
        #expect(throws: SearchProblem.self) { try draft.collectionRule(currentPath: Data([47, 255])) }
    }

    @Test func utf8OffsetsKeepEmojiAndCJKIntact() {
        var snippet = FolioSearchSnippet()
        snippet.text = "🚀 年度报告，已归档"
        snippet.highlights = [(5, 17), (8, 14), (1, 4), (17, 99)].map { start, end in
            var span = FolioSearchHighlight()
            span.byteStart = UInt32(start)
            span.byteEnd = UInt32(end)
            return span
        }
        #expect(snippet.parts == [
            .init(text: "🚀 ", highlighted: false),
            .init(text: "年度报告", highlighted: true),
            .init(text: "，已归档", highlighted: false)
        ])
    }

    @Test func liveSearchAndSavedRuleUseTheSameFiles() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "s\(UUID().uuidString.prefix(8))")
        let folder = root.appending(path: "fixture")
        let child = folder.appending(path: "nested")
        let data = root.appending(path: "data")
        try files.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try Data("notes".utf8).write(to: child.appending(path: "Report.txt"))
        try Data("image".utf8).write(to: child.appending(path: "Report.png"))
        try Data("draft".utf8).write(to: child.appending(path: "Draft.txt"))
        let context = FolioContext(dataDirectory: data, initialDirectory: folder)
        let source = context.source
        let directorySource = LocalDirectorySource(context: context)
        let browser = BrowserState(client: directorySource)
        await browser.loadPending()
        let workspace = UUID()
        let service = LocalFullSearch(context: context)
        var draft = SearchDraft()
        draft.target = .name
        draft.text = "Draft"
        draft.traverse = true
        let model = SearchSession(draft: draft, source: source,
                                  currentPath: context.initialLocation.address.local.path,
                                  delay: .zero, stream: service.stream)
        defer { model.stop() }
        model.start(available: service.isOnline(source))
        try await waitUntil { model.phase != .running }
        #expect(model.phase == .complete)
        #expect(model.hits.map { $0.result.resource.displayName } == ["Draft.txt"])

        var rule = SearchConditionGroup()
        var extensionCondition = SearchCriterion()
        extensionCondition.field = .fileExtension
        extensionCondition.value = "txt"
        rule.criteria = [extensionCondition]
        model.draft.groups = [rule]
        model.draft.text = "Report"
        try await waitUntil { model.phase != .running }
        #expect(model.phase == .complete)
        #expect(model.progress.traversed >= 3)
        #expect(model.hits.map { $0.result.resource.displayName } == ["Report.txt"])
        let report = try #require(model.hits.first?.result.resource)
        #expect(browser.locateReferencedResource(report))
        await browser.loadPending()
        #expect(browser.selectedItems.map(\.name) == ["Report.txt"])
        #expect(browser.currentLocation?.fileLocation?.address.local.path == Data(child.path.utf8))

        // A collection evaluates the predicate against independently known file identities.
        let registration = try await directorySource.collections.create(name: "References")
        let resources = try #require(browser.directory).items.compactMap(\.resource)
        try await directorySource.collections.add(resources.map { try SavedResource($0) }, to: registration)
        let predicate = try model.draft.collectionRule(currentPath: context.initialLocation.address.local.path)
        let smart = try await service.save(name: "Text Reports", rule: predicate, source: source, workspaceID: workspace)
        let collection = try await directorySource.collections.get(smart)
        #expect(collection.collection.name == "Text Reports")
        #expect(collection.members.map(\.name) == ["Report.txt"])
        #expect(collection.members.map(\.origin) == [.dynamic])

        // Removing a presentation must leave the real collection and its
        // dynamic membership, the saved query and the original file intact.
        let views = SavedViewStore(defaults: nil)
        try model.save(name: "Text Reports", in: views)
        let searchSource = try #require(model.viewSource)
        let collectionSource = FileViewSource.location(.collection(smart, source: source))
        let view = NamedFileView(name: "最近修改", configuration: FileViewConfiguration(
            sort: SortSpec(keys: [.desc(.modified)])
        ))
        try views.save(view, for: collectionSource)
        try views.save(view, for: searchSource)
        try views.removeView(view.id, for: collectionSource)
        #expect(views.namedViews(for: collectionSource).isEmpty)
        #expect(views.namedViews(for: searchSource) == [view])
        #expect(views.searches(for: source).first?.draft == model.draft)
        let unchanged = try await directorySource.collections.get(smart)
        #expect(unchanged.collection == collection.collection)
        #expect(unchanged.members == collection.members)
        #expect(try Data(contentsOf: child.appending(path: "Report.txt")) == Data("notes".utf8))

        await #expect(throws: DirectoryFailure.self) {
            try await service.save(name: "Invalid", rule: #"{"version":1,"predicate":{"op":"broken"}}"#,
                                   source: source, workspaceID: workspace)
        }
        #expect(try await directorySource.collections.list(workspaceID: workspace).map(\.name).sorted()
                == ["References", "Text Reports"])

        model.availabilityChanged(available: false)
        #expect(model.phase == .offline)
        #expect(model.hits.isEmpty)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}

@MainActor
private final class DeferredSearch {
    typealias Answer = ([FolioSearchBatch], Error?)
    var waiting: [String: CheckedContinuation<Answer, Never>] = [:]
    var finished: Set<String> = []
    let source: FolioSourceKey = {
        var source = FolioSourceKey()
        source.instanceID = "fixture"
        source.sourceID = "local"
        return source
    }()

    func stream(_ request: FolioSearchRequest, receive: SearchSession.Receive) async throws {
        let text = request.text.text
        let (batches, error) = await withCheckedContinuation { waiting[text] = $0 }
        defer { finished.insert(text) }
        for batch in batches { try receive(batch) }
        if let error { throw error }
    }

    func reply(_ text: String, batches: [FolioSearchBatch], error: Error? = nil) {
        waiting.removeValue(forKey: text)?.resume(returning: (batches, error))
    }

    func batch(name: String, finished: Bool = false) -> FolioSearchBatch {
        var result = FolioSearchResult()
        result.resource.id.source = source
        result.resource.id.objectID = name
        result.resource.address.local.path = Data(("/" + name).utf8)
        result.resource.address.local.kind = .file
        result.resource.displayName = name
        result.origin = .index
        result.indexLevel = 1
        var batch = FolioSearchBatch()
        batch.source = source
        batch.results = [result]
        batch.finished = finished
        return batch
    }
}
