import Foundation
import Observation

/// One ordered list per workspace, shared by the windows of this library.
@MainActor @Observable
final class DirectoryHistory {
    struct Visit: Codable {
        let directory: SavedResource
        let name: String
        let date: Date
        let count: Int
    }

    private let source: FolioSourceKey
    private let file: URL
    private var spaces: [UUID: [Visit]]

    init(folder: URL, source: FolioSourceKey) {
        self.source = source
        file = folder.appending(path: "directory-history.json")
        let saved = try? JSONDecoder().decode([UUID: [Visit]].self, from: Data(contentsOf: file))
        spaces = (saved ?? [:]).mapValues { visits in
            var seen = Set<FolioResourceID>()
            return Array(visits.filter {
                let ref = $0.directory.reference
                return ref.id.source == source && ref.address.local.kind == .directory &&
                    $0.count > 0 && seen.insert(ref.id).inserted
            }.prefix(200))
        }
    }

    func visits(in space: UUID) -> [Visit] { spaces[space] ?? [] }

    func record(_ folder: FolioResource, in space: UUID) {
        guard folder.id.source == source, folder.address.local.kind == .directory,
              folder.capabilities.list, let directory = try? SavedResource(folder) else { return }
        var recent = visits(in: space)
        let count = recent.first { $0.directory.reference.id == folder.id }?.count ?? 0
        recent.removeAll { $0.directory.reference.id == folder.id || $0.directory.location == directory.location }
        let visit = Visit(directory: directory, name: folder.displayName, date: Date(), count: min(count, Int.max - 1) + 1)
        do {
            try save([visit] + recent.prefix(199), in: space)
        } catch {
            NSLog("无法保存目录访问记录：%@", error.localizedDescription)
        }
    }

    func clear(_ space: UUID) throws { try save(nil, in: space) }

    private func save(_ visits: [Visit]?, in space: UUID) throws {
        var updated = spaces
        updated[space] = visits
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        spaces = updated
    }
}
