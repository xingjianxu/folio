import Foundation
import Observation

extension BrowserLocation {
    static func recentFiles(source: FolioSourceKey) -> Self {
        var location = FolioLocation()
        location.source = source
        location.address.virtual = FolioVirtualAddress(kind: .recent, key: "files")
        return Self(location)
    }

    var isRecentFiles: Bool {
        guard let location = fileLocation else { return false }
        return location.address.virtual.kind == .recent && location.address.virtual.key == "files"
    }
}

extension BrowserState {
    var showsRecentFiles: Bool { currentLocation?.isRecentFiles == true }
}

// A sidebar and any number of tabs share one live Spotlight query. A short
// grace period covers the handoff from the first directory read to observation.
@MainActor
final class RecentFiles {
    struct Snapshot: Sendable {
        let id = UUID()
        let files: [RecentFile]
    }

    typealias Updates = AsyncThrowingStream<Snapshot, Error>
    private let start: () -> SpotlightRecentFiles.Results
    private var listeners: [UUID: Updates.Continuation] = [:]
    private var latest: Snapshot?
    private var sidebars: [Sidebar] = []

    private func trimSidebars(to limit: Int = 4) {
        // Never evict a live listing. Doing so could repeatedly restart its task
        // when more than four distinct visibility configurations are on screen.
        while sidebars.count > limit, let index = sidebars.firstIndex(where: { $0.observers == 0 }) {
            sidebars.remove(at: index)
        }
    }

    @MainActor @Observable
    final class Sidebar: Identifiable {
        static let limit = 5
        let query: DirectoryQuery
        private(set) var items: [BrowserItem]?
        private(set) var failure: String?
        var retry = 0
        @ObservationIgnored private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
        @ObservationIgnored private var reading: Task<Void, Never>?
        fileprivate var observers: Int { listeners.count }

        init(query: DirectoryQuery) { self.query = query }

        func observe(_ service: RecentFiles) async {
            let id = UUID()
            let (lifetime, end) = AsyncStream<Void>.makeStream()
            listeners[id] = end
            // A new window rechecks the most recent snapshot. There is one
            // writer per key, independent of which window closes first.
            reading?.cancel()
            reading = Task { await refresh(service) }
            for await _ in lifetime {}
            listeners[id] = nil
            if listeners.isEmpty {
                reading?.cancel()
                reading = nil
                service.trimSidebars()
            }
        }

        private func refresh(_ service: RecentFiles) async {
            guard !Task.isCancelled else { return }
            do {
                for try await snapshot in service.updates() {
                    let rows: [BrowserItem]
                    do {
                        rows = try await snapshot.directory(query, limit: Self.limit).items
                    } catch {
                        guard service.latest?.id == snapshot.id else { continue }
                        throw error
                    }
                    guard !Task.isCancelled else { return }
                    guard service.latest?.id == snapshot.id else { continue }
                    if failure != nil { failure = nil }
                    if let items, items.elementsEqual(rows, by: {
                        $0.name == $1.name && $0.resource == $1.resource && $0.recentFile?.url == $1.recentFile?.url
                    }) { continue }
                    items = rows
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
                for listener in listeners.values { listener.finish() }
            }
        }
    }

    // Retain only small, already filtered display lists across the last window closing.
    func sidebar(source: FolioSourceKey, visibility: VisibilitySettings, excludeHidden: Bool) -> Sidebar {
        let location = BrowserLocation.recentFiles(source: source)
        if let cached = sidebars.first(where: {
            $0.query.location == location && $0.query.visibility == visibility && $0.query.excludeHidden == excludeHidden
        }) { return cached }
        let sidebar = Sidebar(query: DirectoryQuery(location: location, ascending: false, text: "", locate: false,
                                                    excludeHidden: excludeHidden, visibility: visibility))
        trimSidebars(to: 3)
        sidebars.append(sidebar)
        return sidebar
    }

    private var reading: Task<Void, Never>?
    private var stopping: Task<Void, Never>?

    init(start: @escaping () -> SpotlightRecentFiles.Results = { SpotlightRecentFiles().results() }) {
        self.start = start
    }

    static func live() -> RecentFiles {
        #if DEBUG
        if FolioConfiguration.isTesting {
            return RecentFiles {
                let url = FolioConfiguration.dataDirectory.appending(path: "recent-files.json")
                return SpotlightRecentFiles.Results { continuation in
                    let read = Task.detached {
                        do {
                            let pause = url.deletingLastPathComponent().appending(path: "pause-recent-files")
                            while FileManager.default.fileExists(atPath: pause.path) {
                                try await Task.sleep(for: .milliseconds(30))
                            }
                            let files = FileManager.default.fileExists(atPath: url.path)
                                ? try JSONDecoder().decode([RecentFile].self, from: Data(contentsOf: url)) : []
                            continuation.yield(files)
                        } catch { continuation.finish(throwing: error) }
                    }
                    continuation.onTermination = { _ in read.cancel() }
                }
            }
        }
        #endif
        return RecentFiles()
    }

    func updates() -> Updates {
        stopping?.cancel()
        let id = UUID()
        let (stream, continuation) = Updates.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.remove(id) }
        }
        listeners[id] = continuation
        if let latest { continuation.yield(latest) }
        if reading == nil {
            let results = start()
            reading = Task { [weak self] in
                do {
                    for try await files in results {
                        let sorted = await Self.sorted(files)
                        guard !Task.isCancelled, let self else { return }
                        let snapshot = Snapshot(files: sorted)
                        latest = snapshot
                        for listener in listeners.values { listener.yield(snapshot) }
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    for listener in listeners.values { listener.finish(throwing: error) }
                    latest = nil
                    reading = nil
                }
            }
        }
        return stream
    }

    private func remove(_ id: UUID) {
        listeners[id] = nil
        guard listeners.isEmpty else { return }
        stopping = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, listeners.isEmpty else { return }
            reading?.cancel()
            reading = nil
            latest = nil
        }
    }

    @concurrent
    static func canCopyPath(_ url: URL, for resource: FolioResource) async -> Bool {
        guard let current = try? LocalFiles.resource(at: url, source: resource.id.source, rememberLocation: false)
        else { return false }
        return current.id == resource.id && current.address == resource.address && current.capabilities.read
    }

    @concurrent
    private static func sorted(_ files: [RecentFile]) async -> [RecentFile] {
        files.sorted { $0.opened == $1.opened ? $0.url.path < $1.url.path : $0.opened > $1.opened }
    }

    func directory(_ query: DirectoryQuery, limit: Int? = nil) async throws -> BrowserDirectory {
        for try await snapshot in updates() {
            return try await snapshot.directory(query, limit: limit)
        }
        throw CancellationError()
    }
}

extension RecentFiles.Snapshot {
    @concurrent
    func directory(_ query: DirectoryQuery, limit: Int? = nil) async throws -> BrowserDirectory {
        guard let location = query.location, location.isRecentFiles,
              let source = location.fileLocation?.source else { throw DirectoryFailure(.invalidRequest) }
        var result = BrowserDirectory(location: location, name: "最近使用", items: [])
        result.recentSnapshot = id
        var seen = Set<FolioResourceID>()
        var filters: [URL: DirectoryFilter] = [:]
        for file in files {
            try Task.checkCancellation()
            let url = file.url
            guard url.isFileURL, !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }),
                  var resource = try? LocalFiles.resource(at: url, source: source, rememberLocation: false),
                  resource.address.local.kind == .file, resource.capabilities.read,
                  seen.insert(resource.id).inserted else { continue }
            let parent = url.deletingLastPathComponent()
            let filter: DirectoryFilter
            if let cached = filters[parent] {
                filter = cached
            } else {
                var folder = FolioLocation()
                folder.source = source
                folder.address.local.kind = .directory
                folder.address.local.path = LocalFiles.path(of: parent)
                filter = try DirectoryFilter(query.request(at: folder, offset: 0, limit: 1), at: parent)
                if filters.count >= 64 { filters.removeAll() }
                filters[parent] = filter
            }
            if resource.isHidden || parent.pathComponents.contains(where: { $0.hasPrefix(".") }) || filter.hidden(resource) {
                result.hiddenCount += 1
                if query.excludeHidden { continue }
                resource.isHidden = true
            }
            guard let entry = filter.match(resource) else { continue }
            var item = LocalDirectorySource.item(entry)
            item.recentFile = file
            if item.matched, result.locatedID == nil { result.locatedID = item.id }
            result.items.append(item)
            if result.items.count == limit { break }
        }
        return result
    }
}
