import Foundation
import Observation

/// Retain the original directory keys so existing pins survive the removal of manual sorting.
struct DirectoryPinScope: Hashable {
    let source: FolioSourceKey
    let path: String

    static func prefix(for source: FolioSourceKey) -> String {
        "dir:" + [source.instanceID, source.sourceID].map { Data($0.utf8).base64EncodedString() }.joined(separator: ":") + ":"
    }

    var storageKey: String { Self.prefix(for: source) + Data(path.utf8).base64EncodedString() }
}

extension BrowserState {
    var pinScope: DirectoryPinScope? {
        guard let location = currentLocation, !showsRecentFiles, flatOptions == nil else { return nil }
        if let file = location.fileLocation {
            guard case let .local(address) = file.address.value, address.kind == .directory else { return nil }
            let path = String(decoding: address.path, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = String(path.reversed().drop(while: { $0 == "/" }).reversed())
            return DirectoryPinScope(source: file.source, path: stripped.isEmpty ? "/" : stripped)
        }
        return DirectoryPinScope(source: .init(instanceID: "sample", sourceID: "sample"), path: location.id)
    }
}

// The version 1 file also stored row positions. Decode only pins, and keep the
// mode field for readers that predate the switch to automatic directory sorting.
struct DirectoryPins: Codable {
    struct Entry: Codable {
        var isPinned = true
        var pin: Pin?
    }

    struct Pin: Codable, Sendable {
        let name: String
        let resource: SavedResource?
    }

    var mode = "auto"
    var entries: [String: Entry] = [:]

    func isPinned(_ id: String) -> Bool { entries[id] != nil }
}

/// Shared by all browsers of one library. Samples stay in memory.
@Observable
final class DirectoryPinStore {
    private struct Payload: Codable {
        var version = 1
        var scopes: [String: DirectoryPins] = [:]
    }

    let fileURL: URL?
    private var payload = Payload()

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Payload.self, from: data), decoded.version == 1 {
            payload.scopes = decoded.scopes.compactMapValues { snapshot in
                let pinned = snapshot.entries.filter { $0.value.isPinned }
                return pinned.isEmpty ? nil : DirectoryPins(entries: pinned)
            }
        }
    }

    func pinnedDirectories(for source: FolioSourceKey) -> [(DirectoryPinScope, DirectoryPins)] {
        let prefix = DirectoryPinScope.prefix(for: source)
        return payload.scopes.compactMap { key, snapshot in
            guard key.hasPrefix(prefix), let bytes = Data(base64Encoded: String(key.dropFirst(prefix.count))),
                  let path = String(data: bytes, encoding: .utf8) else { return nil }
            return (DirectoryPinScope(source: source, path: path), snapshot)
        }
    }

    func snapshot(for scope: DirectoryPinScope) -> DirectoryPins {
        payload.scopes[scope.storageKey] ?? DirectoryPins()
    }

    func save(_ pins: DirectoryPins, for scope: DirectoryPinScope) throws {
        var next = payload
        next.scopes[scope.storageKey] = pins.entries.isEmpty ? nil : pins
        if let fileURL {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(next).write(to: fileURL, options: .atomic)
        }
        payload = next
    }
}
