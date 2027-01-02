import Foundation
import Observation

/// Only complete, aligned blocks are installed. Absolute row numbers are valid
/// within a result version, never across queries or directory events.
struct DirectoryWindow {
    static let size = 128
    static let capacity = 6
    static let selectionLimit = size * capacity

    // Different filters can return the same directory version and row count.
    // Paging retains this identity. A new result always gets a new one.
    let id = UUID()
    let version: UInt64
    let total: Int
    let query: DirectoryQuery
    let initialRow: Int
    private(set) var blocks: [Int: [BrowserItem]] = [:]

    static func start(_ row: Int) -> Int { row - row % size }

    subscript(row: Int) -> BrowserItem? {
        let start = Self.start(row)
        guard let block = blocks[start], block.indices.contains(row - start) else { return nil }
        return block[row - start]
    }

    var items: [BrowserItem] {
        blocks.keys.sorted().flatMap { blocks[$0] ?? [] }
    }

    func index(of id: BrowserItem.ID) -> Int? {
        for (start, block) in blocks {
            if let index = block.firstIndex(where: { $0.id == id }) { return start + index }
        }
        return nil
    }

    mutating func insert(_ items: [BrowserItem], at start: Int, keeping offsets: [Int]) throws {
        blocks = blocks.filter { offsets.contains($0.key) }
        let existing = Set(blocks.values.joined().map(\.id))
        guard items.allSatisfy({ !existing.contains($0.id) }) else { throw DirectoryFailure(.staleResult) }
        blocks[start] = items
    }

    struct Plan: Equatable {
        let visible: [Int]
        let offsets: [Int]
    }

    /// Cover two recent block reads plus scheduling slack. A discontinuous
    /// jump tells us where to land, but says little about the next movement.
    func plan(for rows: Range<Int>, movement: Int, elapsed: TimeInterval, latency: TimeInterval) -> Plan {
        let first = Self.start(rows.lowerBound)
        let last = Self.start(rows.upperBound - 1)
        let visible = Array(stride(from: first, through: last, by: Self.size).prefix(Self.capacity))
        let speed = elapsed > 0 && abs(movement) < Self.size * 3
            ? Double(abs(movement)) / max(elapsed, 0.001) : 0
        let distance = speed * (2 * latency + 0.05)
        let ahead = Int(min(3, max(1, ceil(distance / Double(Self.size)))))
        let direction = movement < 0 ? -Self.size : Self.size
        var offsets = visible
        for step in 1...ahead {
            offsets.append((movement < 0 ? first : last) + step * direction)
        }
        offsets.append((movement < 0 ? last : first) - direction)
        return Plan(visible: visible, offsets: Array(offsets.filter { (0..<total).contains($0) }.prefix(Self.capacity)))
    }
}

extension BrowserDirectory {
    /// Only materialize results that fit in the existing per-pane cache. Keep
    /// large listings virtual using directory result selections. A stale page
    /// invalidates the entire read.
    @MainActor
    mutating func completeSelectionScope(using client: any DirectoryEventClient) async throws {
        guard var window, window.total <= DirectoryWindow.selectionLimit else { return }
        for start in stride(from: 0, to: window.total, by: DirectoryWindow.size) where window.blocks[start] == nil {
            let page = try await client.block(at: start, window: window, directory: self)
            try window.insert(page, at: start, keeping: Array(window.blocks.keys))
        }
        items = window.items
        self.window = window
    }
}

/// Each pane owns one listing for the lifetime of a query. An ordinary
/// directory replacement replaces this object too. Within a version, rows
/// observe just their aligned block, including while the block is missing.
/// Other consumers (selection, inspector, grids) still observe a value snapshot.
final class DirectoryListing: Observable {
    private let changes = ObservationRegistrar()
    private var value: BrowserDirectory?
    private(set) var snapshotRevision: UInt64 = 0

    init(_ directory: BrowserDirectory? = nil) {
        value = directory
    }

    var hasDirectory: Bool { value != nil }
    var location: BrowserLocation? { value?.location }
    var name: String? { value?.name }
    var warning: String? { value?.warning }
    var collection: CollectionContents? { value?.collection }
    var resource: FolioResource? { value?.resource }
    var hiddenCount: Int { value?.hiddenCount ?? 0 }
    var windowID: UUID? { value?.window?.id }
    var initialRow: Int? { value?.window?.initialRow }
    var cursor: FolioEventCursor? { value?.cursor }
    var locatedID: BrowserItem.ID? { value?.locatedID }
    var version: UInt64? { value?.window?.version }
    var total: Int? { value?.window?.total }

    var snapshot: BrowserDirectory? {
        changes.access(self, keyPath: \.snapshot)
        return value
    }

    // Native text cells share a single page observer. Looking up a cached
    // value while AppKit creates a view must not subscribe the whole table.
    var residentBlocks: Set<Int> { value?.window.map { Set($0.blocks.keys) } ?? [] }
    func residentItem(at row: Int) -> BrowserItem? { value?.window?[row] }

    private subscript(block start: Int) -> [BrowserItem]? {
        changes.access(self, keyPath: \.[block: start])
        return value?.window?.blocks[start]
    }

    subscript(row: Int) -> BrowserItem? {
        let start = DirectoryWindow.start(row)
        guard let items = self[block: start], items.indices.contains(row - start) else { return nil }
        return items[row - start]
    }

    /// A resident ID can only disappear when its own block is evicted.
    /// A missing ID could arrive in any block.
    func index(of id: BrowserItem.ID) -> Int? {
        guard let row = value?.window?.index(of: id) else {
            changes.access(self, keyPath: \.snapshot)
            return nil
        }
        changes.access(self, keyPath: \.[block: DirectoryWindow.start(row)])
        return row
    }

    /// Only install validated cache misses. Keep the query metadata fixed.
    func install(_ items: [BrowserItem], at start: Int, keeping offsets: [Int]) throws {
        guard var directory = value, var window = directory.window else { throw DirectoryFailure(.staleResult) }
        guard window.blocks[start] == nil else { return }
        let previous = Set(window.blocks.keys)
        try window.insert(items, at: start, keeping: offsets)
        directory.window = window
        directory.items = window.items
        let changed = previous.symmetricDifference(window.blocks.keys)
        for start in changed { changes.willSet(self, keyPath: \.[block: start]) }
        changes.withMutation(of: self, keyPath: \.snapshot) {
            value = directory
            snapshotRevision &+= 1
        }
        for start in changed { changes.didSet(self, keyPath: \.[block: start]) }
    }
}
