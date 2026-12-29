import Foundation
import Observation

struct SearchHit: Identifiable {
    let result: FolioSearchResult

    var id: String { result.resource.id.objectID }
    var path: String { String(decoding: result.resource.address.local.path, as: UTF8.self) }
}

struct SearchProgress: Equatable {
    var indexed: UInt64 = 0
    var traversed: UInt64 = 0
    var inaccessible: UInt64 = 0
    var traversing = false
    var limited = false
    var finished = false
}

@MainActor @Observable
final class SearchSession {
    typealias Receive = @MainActor (FolioSearchBatch) throws -> Void
    typealias Stream = @MainActor (FolioSearchRequest, _ receive: Receive) async throws -> Void

    enum Phase: Equatable {
        case editing, running, complete, cancelled, offline, failed(String)
    }

    var draft: SearchDraft {
        didSet {
            if draft != oldValue, started { restart() }
        }
    }

    private(set) var phase = Phase.editing
    private(set) var hits: [SearchHit] = []
    private(set) var progress = SearchProgress()
    let source: FolioSourceKey
    private(set) var currentPath: Data?
    private let originalPath: Data?
    private(set) var savedSearch: SavedSearch?

    var viewSource: FileViewSource? {
        guard let savedSearch, savedSearch.draft == draft else { return nil }
        return .search(savedSearch.id)
    }

    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let stream: Stream
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var identities = Set<String>()
    @ObservationIgnored private var folioIDs = Set<String>()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var available = true

    init(draft: SearchDraft, source: FolioSourceKey, currentPath: Data?,
         delay: Duration = .milliseconds(220), stream: @escaping Stream) {
        self.draft = draft
        self.source = source
        self.currentPath = currentPath
        originalPath = currentPath
        self.delay = delay
        self.stream = stream
    }

    func save(name: String, in store: SavedViewStore) throws {
        savedSearch = try store.saveSearch(name: name, draft: draft, source: source, currentPath: currentPath)
    }

    func removeSavedSearch(from store: SavedViewStore) throws {
        guard let savedSearch else { return }
        try store.removeSearch(savedSearch.id)
        self.savedSearch = nil
    }

    func open(_ search: SavedSearch) throws {
        guard search.belongs(to: source) else { throw SavedViewStore.Problem.invalidSource }
        let path = search.draft.scope == .currentFolder ? search.currentPath : originalPath
        _ = try search.draft.makeRequest(source: source, currentPath: path)
        savedSearch = search
        currentPath = path
        if draft != search.draft {
            draft = search.draft
        } else if started {
            // Identical terms saved in different folders still require a new request.
            restart()
        }
    }

    func start(available: Bool) {
        started = true
        self.available = available
        restart()
    }

    func availabilityChanged(available: Bool) {
        guard self.available != available else { return }
        self.available = available
        if started { restart() }
    }

    func stop() {
        started = false
        invalidate()
    }

    func cancel() {
        invalidate()
        phase = .cancelled
    }

    func restart() {
        let revision = invalidate()
        clearResults()
        guard available else {
            phase = .offline
            return
        }
        guard draft.hasCriteria else {
            phase = .editing
            return
        }
        let request: FolioSearchRequest
        do {
            request = try draft.makeRequest(source: source, currentPath: currentPath)
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        phase = .running
        job = Task { [weak self, delay, stream] in
            do {
                try await Task.sleep(for: delay)
                try await stream(request) { [weak self] batch in
                    guard let self, self.revision == revision, !Task.isCancelled else { throw CancellationError() }
                    try self.receive(batch)
                }
                guard let self, self.revision == revision, !Task.isCancelled else { return }
                guard self.progress.finished else { throw SearchProblem.stale }
                self.phase = .complete
            } catch {
                guard let self, self.revision == revision, !Task.isCancelled else { return }
                self.fail(error)
            }
        }
    }

    @discardableResult
    private func invalidate() -> UUID {
        revision = UUID()
        job?.cancel()
        job = nil
        return revision
    }

    private func clearResults() {
        hits = []
        progress = SearchProgress()
        identities.removeAll(keepingCapacity: true)
        folioIDs.removeAll(keepingCapacity: true)
    }

    private func receive(_ batch: FolioSearchBatch) throws {
        guard batch.source == source, !progress.finished,
              batch.examined >= progress.indexed, batch.traversalExamined >= progress.traversed,
              batch.traversalFailed >= progress.inaccessible else { throw SearchProblem.stale }
        var newHits: [SearchHit] = []
        for item in batch.results {
            let resource = item.resource
            try resource.validate()
            guard resource.id.source == source, case .local? = resource.address.value else {
                throw SearchProblem.stale
            }
            guard !identities.contains(resource.id.objectID),
                  !item.hasFolioID || !folioIDs.contains(item.folioID) else { continue }
            identities.insert(resource.id.objectID)
            if item.hasFolioID { folioIDs.insert(item.folioID) }
            newHits.append(SearchHit(result: item))
        }
        hits.append(contentsOf: newHits)
        progress = SearchProgress(indexed: batch.examined, traversed: batch.traversalExamined,
                                  inaccessible: batch.traversalFailed, traversing: batch.traversing,
                                  limited: progress.limited || batch.limitReached, finished: batch.finished)
    }

    private func fail(_ error: Error) {
        clearResults()
        if let problem = error as? SearchProblem, case .offline = problem {
            phase = .offline
        } else {
            phase = .failed(error.localizedDescription)
        }
    }
}

@MainActor
struct LocalFullSearch {
    let context: FolioContext

    func isOnline(_ source: FolioSourceKey) -> Bool {
        context.source == source
    }

    func stream(_ request: FolioSearchRequest, receive: SearchSession.Receive) async throws {
        guard isOnline(request.scope.source) else { throw SearchProblem.offline }
        for try await batch in context.information.search(request) {
            try Task.checkCancellation()
            try receive(batch)
        }
        try Task.checkCancellation()
    }

    func save(name: String, rule: String, source: FolioSourceKey, workspaceID: UUID) async throws -> String {
        guard isOnline(source) else { throw SearchProblem.offline }
        var create = CollectionEdit.Create()
        create.name = name
        create.workspaceID = workspaceID.uuidString
        create.predicateJson = rule
        return try await LocalCollections(context: context).edit(.create(create))
    }
}
