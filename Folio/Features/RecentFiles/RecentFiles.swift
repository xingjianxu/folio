import Foundation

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
                    do {
                        let files = FileManager.default.fileExists(atPath: url.path)
                            ? try JSONDecoder().decode([RecentFile].self, from: Data(contentsOf: url)) : []
                        continuation.yield(files)
                    } catch { continuation.finish(throwing: error) }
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
