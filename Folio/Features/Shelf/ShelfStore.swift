import Foundation
import Observation

/// All windows share this shelf document. The first shelf is always global.
@MainActor @Observable
final class ShelfStore {
    static let shared = FolioConfiguration.usesSamples ? nil : try? ShelfStore()

    enum Failure: Error {
        case unsupportedVersion, invalidShelf, missingShelf, lastGlobalShelf, invalidGroupName, missingGroup, missingEntry
    }

    private struct Document: Codable, Sendable {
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
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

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
    func add(named name: String, for space: SpaceConfiguration? = nil) async throws -> UUID {
        try await update {
            let shelf = SavedShelf(name: name, spaceID: space?.id)
            return (shelves + [shelf], shelf.id)
        }
    }

    func remove(_ id: UUID, in space: SpaceConfiguration? = nil) async throws {
        try await update {
            var next = shelves
            next.remove(at: try index(of: id, in: space))
            guard let first = next.firstIndex(where: { $0.spaceID == nil }) else { throw Failure.lastGlobalShelf }
            if first != 0 { next.insert(next.remove(at: first), at: 0) }
            return (next, ())
        }
    }

    @discardableResult
    func edit<Result>(_ id: UUID, in space: SpaceConfiguration? = nil,
                      _ change: (inout SavedShelf) throws -> Result) async throws -> Result {
        try await update {
            let index = try index(of: id, in: space)
            var next = shelves
            let result = try change(&next[index])
            guard next[index].id == id, next[index].spaceID == shelves[index].spaceID else { throw Failure.invalidShelf }
            return (next[index] == shelves[index] ? nil : next, result)
        }
    }

    /// Wait for the previous write before reading the snapshot. A failed
    /// write leaves the last durable snapshot available to the next edit.
    private func update<Result>(_ change: () throws -> ([SavedShelf]?, Result)) async throws -> Result {
        if writing {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            writing = true
        }
        defer {
            if waiting.isEmpty { writing = false }
            else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        let (next, result) = try change()
        if let next {
            try await Self.persist(Document(shelves: next), at: url)
            shelves = next
        }
        return result
    }

    func waitForWrites() async {
        while writing, !Task.isCancelled { try? await update { (nil, ()) } }
    }

    private func index(of id: UUID, in space: SpaceConfiguration?) throws -> Int {
        guard let index = shelves.firstIndex(where: { $0.id == id && $0.isVisible(in: space) }) else {
            throw Failure.missingShelf
        }
        return index
    }

    @concurrent
    private static func persist(_ document: Document, at url: URL) async throws {
        try document.validate()
        let data = try JSONEncoder().encode(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }
}
