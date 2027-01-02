import Foundation
import SQLite3

extension FileInformation {
    /// Use only the existing name/path index. Inspect the filesystem for
    /// matching paths only, running off FileInformation and caching DirectoryFilter per parent.
    func commandMatches(_ query: CommandQuery, visibility: VisibilitySettings, showHidden: Bool) async throws -> [FolioResource] {
        guard query.searchesIndex else { return [] }
        try open()
        let hasIndex = try await indexWorker.ensureReadyIfExists()
        guard hasIndex else { return [] }
        let source = self.source
        let settings = self.settings
        let indexURL = indexWorker.databaseURL
        let generation = scanGeneration
        let generationState = self.generationState

        return try await BackgroundIO.run(on: BackgroundIO.searchQueue) { flag in
            enum CachedFilter {
                case none
                case filter(DirectoryFilter)
                case failed
            }
            let db = try CatalogDatabase(indexURL, readOnly: true)
            var filters: [Data: CachedFilter] = [:]
            var after: Int64 = 0
            var matches: [(Int, FolioResource)] = []
            let sql = "SELECT id, path, name, version FROM docs WHERE id > ? ORDER BY id LIMIT 128"
            while true {
                try flag.check()
                guard generationState.withLock({ $0 }) == generation else { return [] }
                let start = after
                try db.execute(sql, [.integer(after)]) { row in
                    try flag.check()
                    after = sqlite3_column_int64(row, 0)
                    guard let bytes = CatalogDatabase.optionalData(row, 1),
                          let storedVersion = CatalogDatabase.optionalString(row, 3),
                          let path = String(data: bytes, encoding: .utf8) else { return }
                    let displayName = CatalogDatabase.optionalString(row, 2)
                        ?? String(path.split(separator: "/").last ?? "")
                    guard let match = query.match(displayName, path: path),
                          matches.count < 50 || match.rank < (matches.last?.0 ?? Int.max),
                          settings.scope(for: bytes) != nil,
                          let url = try? bytes.indexURL(), !NetworkVolumes.reserved(url), NetworkVolumes.known(url) == nil,
                          let version = try? LocalFiles.version(at: url), version == storedVersion,
                          let resource = try? LocalFiles.resource(at: url, source: source, rememberLocation: false),
                          resource.capabilities.read, ![.other, .symlink].contains(resource.address.local.kind),
                          query.scope != .folders || resource.browserKind == .directory else { return }
                    if !showHidden {
                        guard !resource.isHidden, !url.pathComponents.contains(where: { $0.hasPrefix(".") }) else { return }
                        let parent = url.deletingLastPathComponent()
                        let parentPath = LocalFiles.path(of: parent)
                        let cached: CachedFilter
                        if let existing = filters[parentPath] {
                            cached = existing
                        } else {
                            var location = FolioLocation()
                            location.source = source
                            location.address.local.kind = .directory
                            location.address.local.path = parentPath
                            if let rules = visibility.resolved(at: location) {
                                var request = DirectoryPageQuery()
                                request.location = location
                                request.visibility = rules
                                if let filter = try? DirectoryFilter(request, at: parent) {
                                    cached = .filter(filter)
                                } else {
                                    cached = .failed
                                }
                            } else {
                                cached = .none
                            }
                            filters[parentPath] = cached
                        }
                        switch cached {
                        case .none: break
                        case .filter(let filter):
                            guard !filter.hidden(resource) else { return }
                        case .failed:
                            return
                        }
                    }
                    let position = matches.firstIndex { $0.0 > match.rank } ?? matches.endIndex
                    matches.insert((match.rank, resource), at: position)
                    if matches.count > 50 { matches.removeLast() }
                }
                if after == start || (matches.count == 50 && matches.last?.0 == 0) { break }
            }
            return matches.map(\.1)
        }
    }
}
