import Foundation
import SQLite3

extension FileInformation {
    /// Use only the existing name/path index. Inspect the filesystem for
    /// matching paths only, in small batches so other library reads can run.
    func commandMatches(_ query: CommandQuery, visibility: VisibilitySettings, showHidden: Bool) async throws -> [FolioResource] {
        guard query.searchesIndex, try indexSettings().indexedDocuments > 0, let index else { return [] }
        let generation = scanGeneration
        var after: Int64 = 0
        var matches: [(Int, FolioResource)] = []
        let sql = "SELECT id,path,version FROM docs WHERE id>? ORDER BY id LIMIT 128"
        while true {
            try Task.checkCancellation()
            guard scanGeneration == generation else { return [] }
            let start = after
            try index.execute(sql, [.integer(after)]) { row in
                try Task.checkCancellation()
                after = sqlite3_column_int64(row, 0)
                let bytes = try CatalogDatabase.data(row, 1)
                guard let path = String(data: bytes, encoding: .utf8),
                      let name = path.split(separator: "/").last,
                      let match = query.match(String(name), path: path),
                      matches.count < 50 || match.rank < (matches.last?.0 ?? Int.max),
                      settings.scope(for: bytes) != nil,
                      let url = try? bytes.indexURL(), !NetworkVolumes.reserved(url), NetworkVolumes.known(url) == nil,
                      let version = try? LocalFiles.version(at: url), version == String(cString: sqlite3_column_text(row, 2)),
                      let resource = try? LocalFiles.resource(at: url, source: source, rememberLocation: false),
                      resource.capabilities.read, ![.other, .symlink].contains(resource.address.local.kind),
                      query.scope != .folders || resource.browserKind == .directory else { return }
                if !showHidden {
                    guard !resource.isHidden, !url.pathComponents.contains(where: { $0.hasPrefix(".") }) else { return }
                    let parent = url.deletingLastPathComponent()
                    var location = FolioLocation()
                    location.source = source
                    location.address.local.kind = .directory
                    location.address.local.path = LocalFiles.path(of: parent)
                    if let rules = visibility.resolved(at: location) {
                        var request = DirectoryPageQuery()
                        request.location = location
                        request.visibility = rules
                        guard let filter = try? DirectoryFilter(request, at: parent), !filter.hidden(resource) else { return }
                    }
                }
                let position = matches.firstIndex { $0.0 > match.rank } ?? matches.endIndex
                matches.insert((match.rank, resource), at: position)
                if matches.count > 50 { matches.removeLast() }
            }
            if after == start || (matches.count == 50 && matches.last?.0 == 0) { break }
            await Task.yield()
        }
        return matches.map(\.1)
    }
}
