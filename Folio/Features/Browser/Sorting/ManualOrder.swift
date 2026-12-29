import Foundation

/// Ordering mode for a real directory or collection view.
enum ManualOrderMode: String, Codable, Sendable, Equatable {
    /// Use automatic sort (name / attribute / sort chain); pinned items stay on top.
    case auto
    /// Apply persisted per-scope `manualOrder` positions (pinned items first).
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

    /// Collision-free dictionary key for file-backed persistence.
    var storageKey: String {
        switch self {
        case let .directory(instanceID, sourceID, path):
            let encoded = [instanceID, sourceID, path]
                .map { Data($0.utf8).base64EncodedString() }
                .joined(separator: ":")
            return "dir:\(encoded)"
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
    mutating func setPinned(_ pinned: Bool, for itemID: String) {
        if pinned {
            var entry = entries[itemID] ?? ManualOrderEntry(manualOrder: nil, isPinned: true)
            entry.isPinned = true
            entries[itemID] = entry
        } else if var entry = entries[itemID] {
            if entry.manualOrder == nil {
                entries.removeValue(forKey: itemID)
            } else {
                entry.isPinned = false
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
                return ManualOrderEntry(manualOrder: nil, isPinned: true)
            }
        }
    }

    /// Apply this snapshot on top of an already automatically sorted item list.
    /// Preserves the input order as the tie-breaker for equal/missing positions.
    func apply(to autoSorted: [BrowserItem]) -> [BrowserItem] {
        guard mode == .manual || autoSorted.contains(where: { isPinned($0.id) }) else {
            return autoSorted
        }
        return autoSorted.enumerated()
            .sorted { lhs, rhs in
                let lp = isPinned(lhs.element.id)
                let rp = isPinned(rhs.element.id)
                if lp != rp { return lp && !rp }
                if mode == .manual {
                    let lo = entries[lhs.element.id]?.manualOrder
                    let ro = entries[rhs.element.id]?.manualOrder
                    switch (lo, ro) {
                    case let (a?, b?) where a != b: return a < b
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: break
                    }
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// Persistence abstraction for per-scope manual ordering and pinning.
protocol ManualOrderStoring: AnyObject {
    func snapshot(for scope: ManualOrderScope) -> ManualOrderSnapshot
    func save(_ snapshot: ManualOrderSnapshot, for scope: ManualOrderScope)
}

/// Ephemeral store used by unit/UI tests and isolated fixtures.
final class InMemoryManualOrderStore: ManualOrderStoring {
    private var snapshots: [String: ManualOrderSnapshot] = [:]

    func snapshot(for scope: ManualOrderScope) -> ManualOrderSnapshot {
        snapshots[scope.storageKey] ?? ManualOrderSnapshot()
    }

    func save(_ snapshot: ManualOrderSnapshot, for scope: ManualOrderScope) {
        if snapshot.mode == .auto && snapshot.entries.isEmpty {
            snapshots.removeValue(forKey: scope.storageKey)
        } else {
            snapshots[scope.storageKey] = snapshot
        }
    }
}

/// File-backed JSON store so manual order and pins persist across app restarts.
final class FileManualOrderStore: ManualOrderStoring {
    private struct Payload: Codable {
        var version: Int = 1
        var scopes: [String: ManualOrderSnapshot] = [:]
    }

    let fileURL: URL
    private var payload: Payload

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Payload.self, from: data),
           decoded.version == 1 {
            payload = decoded
        } else {
            payload = Payload()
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
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

enum ManualOrderDefaults {
    static func defaultStore() -> any ManualOrderStoring {
        if FolioConfiguration.isTesting {
            return InMemoryManualOrderStore()
        }
        let url = FolioConfiguration.dataDirectory.appendingPathComponent("manual-order.json")
        return FileManualOrderStore(fileURL: url)
    }
}
