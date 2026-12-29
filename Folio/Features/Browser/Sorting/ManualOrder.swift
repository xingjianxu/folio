import Foundation
import Observation

/// Ordering mode for a real directory or collection view.
enum ManualOrderMode: String, Codable, Sendable, Equatable {
    /// Use automatic sort (name / attribute / sort chain).
    case auto
    /// Apply persisted per-scope `manualOrder` positions.
    case manual
}

/// Identifies a view whose manual order and pin state are stored independently.
enum ManualOrderScope: Hashable, Codable, Sendable {
    case directory(instanceID: String, sourceID: String, path: String)
    case collection(id: String)

    static func normalizedDirectory(instanceID: String, sourceID: String, path: String) -> ManualOrderScope {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasSuffix("/")
            ? String(trimmed.reversed().drop(while: { $0 == "/" }).reversed())
            : trimmed
        let normalized = stripped.isEmpty ? "/" : stripped
        return .directory(instanceID: instanceID, sourceID: sourceID, path: normalized)
    }

    static func directoryPrefix(instanceID: String, sourceID: String) -> String {
        "dir:" + [instanceID, sourceID].map { Data($0.utf8).base64EncodedString() }.joined(separator: ":") + ":"
    }

    /// Collision-free dictionary key for file-backed persistence.
    var storageKey: String {
        switch self {
        case let .directory(instanceID, sourceID, path):
            return Self.directoryPrefix(instanceID: instanceID, sourceID: sourceID) + Data(path.utf8).base64EncodedString()
        case let .collection(id):
            return "col:\(Data(id.utf8).base64EncodedString())"
        }
    }
}

/// Persisted manual sort position and pin flag for one item inside one scope.
struct ManualOrderEntry: Codable, Equatable, Sendable {
    /// `nil` when the item is pinned while the scope is in `.auto` mode.
    var manualOrder: Int64?
    var isPinned: Bool
    // Older snapshots contain only the flag and the encoded item ID.
    var pin: Pin?

    struct Pin: Codable, Equatable, Sendable {
        let name: String
        let resource: SavedResource?
    }
}

/// Complete manual ordering and pin snapshot for a single directory or collection scope.
struct ManualOrderSnapshot: Codable, Equatable, Sendable {
    var mode: ManualOrderMode
    var entries: [String: ManualOrderEntry]

    init(mode: ManualOrderMode = .auto, entries: [String: ManualOrderEntry] = [:]) {
        self.mode = mode
        self.entries = entries
    }

    /// Returns the persisted manual position only when `.manual` mode is active.
    func manualOrder(for itemID: String) -> Int64? {
        guard mode == .manual else { return nil }
        return entries[itemID]?.manualOrder
    }

    func isPinned(_ itemID: String) -> Bool {
        entries[itemID]?.isPinned ?? false
    }

    var pinnedCount: Int {
        entries.values.reduce(0) { $0 + ($1.isPinned ? 1 : 0) }
    }

    var hasPinnedItems: Bool {
        entries.values.contains(where: \.isPinned)
    }

    /// Assign sequential `0..<N` manual positions to `orderedIDs`, keeping any
    /// omitted previously ordered entries after them in their existing relative order.
    /// Existing `isPinned` flags are preserved.
    mutating func reorder(_ orderedIDs: [String]) {
        var seen = Set<String>()
        let uniqueOrdered = orderedIDs.filter { seen.insert($0).inserted }

        let remaining = entries
            .filter { !seen.contains($0.key) }
            .sorted { lhs, rhs in
                switch (lhs.value.manualOrder, rhs.value.manualOrder) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.key < rhs.key
                }
            }
            .map(\.key)

        var position: Int64 = 0
        for id in uniqueOrdered {
            var entry = entries[id] ?? ManualOrderEntry(manualOrder: nil, isPinned: false)
            entry.manualOrder = position
            entries[id] = entry
            position += 1
        }
        for id in remaining {
            var entry = entries[id] ?? ManualOrderEntry(manualOrder: nil, isPinned: false)
            entry.manualOrder = position
            entries[id] = entry
            position += 1
        }
        mode = .manual
    }

    /// Toggle pinning for `itemID` without altering `manualOrder` values of neighbors.
    /// Drops the entry if it becomes both unpinned and unordered.
    mutating func setPinned(_ pinned: Bool, for itemID: String, pin: ManualOrderEntry.Pin? = nil) {
        if pinned {
            var entry = entries[itemID] ?? ManualOrderEntry(manualOrder: nil, isPinned: true)
            entry.isPinned = true
            if let pin { entry.pin = pin }
            entries[itemID] = entry
        } else if var entry = entries[itemID] {
            if entry.manualOrder == nil {
                entries.removeValue(forKey: itemID)
            } else {
                entry.isPinned = false
                entry.pin = nil
                entries[itemID] = entry
            }
        }
    }

    /// Remove only `itemID`'s entry, preserving neighboring items' exact `manualOrder` values.
    mutating func removeEntry(for itemID: String) {
        entries.removeValue(forKey: itemID)
    }

    /// Switch back to automatic sort mode. By default preserves pinned items
    /// (with `manualOrder = nil`); pass `clearPins: true` to also clear all pins.
    mutating func restoreAutomaticSort(clearPins: Bool = false) {
        mode = .auto
        if clearPins {
            entries.removeAll()
        } else {
            entries = entries.compactMapValues { entry in
                guard entry.isPinned else { return nil }
                return ManualOrderEntry(manualOrder: nil, isPinned: true, pin: entry.pin)
            }
        }
    }

    /// Apply this snapshot on top of an already automatically sorted item list.
    /// Preserves the input order as the tie-breaker for equal/missing positions.
    func apply(to autoSorted: [BrowserItem]) -> [BrowserItem] {
        guard mode == .manual else { return autoSorted }
        return autoSorted.enumerated()
            .sorted { lhs, rhs in
                switch (entries[lhs.element.id]?.manualOrder, entries[rhs.element.id]?.manualOrder) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// Shared by all browsers of one library. A nil URL keeps samples and fixtures in memory.
@Observable
final class ManualOrderStore {
    private struct Payload: Codable {
        var version: Int = 1
        var scopes: [String: ManualOrderSnapshot] = [:]
    }

    let fileURL: URL?
    private var payload: Payload

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Payload.self, from: data),
           decoded.version == 1 {
            payload = decoded
        } else {
            payload = Payload()
        }
    }

    func pinnedDirectories(for source: FolioSourceKey) -> [(ManualOrderScope, ManualOrderSnapshot)] {
        let prefix = ManualOrderScope.directoryPrefix(instanceID: source.instanceID, sourceID: source.sourceID)
        return payload.scopes.compactMap { key, snapshot in
            guard key.hasPrefix(prefix), snapshot.hasPinnedItems,
                  let bytes = Data(base64Encoded: String(key.dropFirst(prefix.count))),
                  let path = String(data: bytes, encoding: .utf8) else { return nil }
            return (.directory(instanceID: source.instanceID, sourceID: source.sourceID, path: path), snapshot)
        }
    }

    func snapshot(for scope: ManualOrderScope) -> ManualOrderSnapshot {
        payload.scopes[scope.storageKey] ?? ManualOrderSnapshot()
    }

    func save(_ snapshot: ManualOrderSnapshot, for scope: ManualOrderScope) {
        if snapshot.mode == .auto && snapshot.entries.isEmpty {
            payload.scopes.removeValue(forKey: scope.storageKey)
        } else {
            payload.scopes[scope.storageKey] = snapshot
        }
        persist()
    }

    private func persist() {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
