import Foundation
import Observation

/// All windows share this shelf document. The first shelf is always global.
@MainActor @Observable
final class ShelfStore {
    static let shared = FolioConfiguration.usesSamples ? nil : try? ShelfStore()

    enum Failure: Error {
        case unsupportedVersion, invalidShelf, missingShelf, lastGlobalShelf, invalidGroupName, missingGroup, missingEntry
    }

    private struct Document: Codable {
        var version = 1
        var shelves: [SavedShelf]

        func validate() throws {
            guard version == 1 else { throw Failure.unsupportedVersion }
            guard let first = shelves.first, first.spaceID == nil,
                  Set(shelves.map(\.id)).count == shelves.count else { throw Failure.invalidShelf }
            for shelf in shelves { try shelf.validate() }
        }
    }

    private let url: URL
    private var shelves: [SavedShelf]

    init(url: URL = FolioConfiguration.dataDirectory.appending(path: "shelves.json")) throws {
        self.url = url
        do {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
            try document.validate()
            shelves = document.shelves
        } catch CocoaError.fileReadNoSuchFile {
            shelves = [SavedShelf(name: "暂存区")]
        }
    }

    func visible(in space: SpaceConfiguration? = nil) -> [SavedShelf] {
        shelves.filter { $0.isVisible(in: space) }
    }

    @discardableResult
    func add(named name: String, for space: SpaceConfiguration? = nil) throws -> UUID {
        let shelf = SavedShelf(name: name, spaceID: space?.id)
        try save(shelves + [shelf])
        return shelf.id
    }

    func remove(_ id: UUID, in space: SpaceConfiguration? = nil) throws {
        var next = shelves
        next.remove(at: try index(of: id, in: space))
        guard let first = next.firstIndex(where: { $0.spaceID == nil }) else { throw Failure.lastGlobalShelf }
        if first != 0 { next.insert(next.remove(at: first), at: 0) }
        try save(next)
    }

    /// Mutate the latest snapshot synchronously so a window cannot overwrite
    /// another window's edits by saving an old copy. Publish only after writing.
    @discardableResult
    func edit<Result>(_ id: UUID, in space: SpaceConfiguration? = nil,
                      _ change: (inout SavedShelf) throws -> Result) throws -> Result {
        let index = try index(of: id, in: space)
        var next = shelves
        let result = try change(&next[index])
        guard next[index].id == id, next[index].spaceID == shelves[index].spaceID else { throw Failure.invalidShelf }
        if next[index] != shelves[index] { try save(next) }
        return result
    }

    private func index(of id: UUID, in space: SpaceConfiguration?) throws -> Int {
        guard let index = shelves.firstIndex(where: { $0.id == id && $0.isVisible(in: space) }) else {
            throw Failure.missingShelf
        }
        return index
    }

    private func save(_ next: [SavedShelf]) throws {
        let document = Document(shelves: next)
        try document.validate()
        let data = try JSONEncoder().encode(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        shelves = next
    }
}
