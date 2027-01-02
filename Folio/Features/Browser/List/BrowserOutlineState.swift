import Foundation
import Observation

/// Per-tab presentation state. File commands still use the owning BrowserState,
/// never a child browser whose selection could differ from the visible rows.
@Observable
final class BrowserOutlineState {
    struct Row {
        let item: BrowserItem
        let depth: Int
        let parent: BrowserItem?
        let localIndex: Int
    }

    /// A missing window is a range of rows, not one placeholder object per file.
    struct Gap {
        var range: Range<Int>
        var localStart: Int
        var listing: DirectoryListing
    }

    struct Rows {
        var gaps: [Gap] = []
        var listings: [DirectoryListing] = []
        var items: [BrowserItem] = []
        var byPosition: [Int: Row] = [:]
        var positions: [BrowserItem.ID: Int] = [:]
        var descendants: [BrowserItem.ID: Range<Int>] = [:]
        var count = 0

        subscript(_ id: BrowserItem.ID) -> Row? {
            positions[id].flatMap { byPosition[$0] }
        }
    }

    final class Branch {
        let item: BrowserItem
        let location: BrowserLocation
        let parent: BrowserItem.ID?
        var listing: DirectoryListing?
        var reader: Task<Void, Never>?
        var observer: Task<Void, Never>?
        var recursive = false
        var observingChanges = false
        var reveal: FolioResource?
        var pinnedFolders: [Int: BrowserItem] = [:]

        init(_ item: BrowserItem, at location: BrowserLocation, parent: BrowserItem.ID?) {
            self.item = item
            self.location = location
            self.parent = parent
        }

        func cancel() {
            reader?.cancel()
            observer?.cancel()
        }

        deinit { cancel() }
    }

    /// Hidden branches retain identities and page hints only. A child is
    /// reopened only after its parent returns the same ID at the same location.
    struct Remembered {
        let parent: BrowserItem.ID?
        let location: BrowserLocation
        var children: [BrowserItem.ID: (location: BrowserLocation, row: Int)] = [:]
    }

    @ObservationIgnored var remembered: [BrowserItem.ID: Remembered] = [:]
    @ObservationIgnored var branches: [BrowserItem.ID: Branch] = [:]
    @ObservationIgnored var queue: ArraySlice<Branch> = []
    static let observerLimit = 12
    @ObservationIgnored var watched: [BrowserItem.ID] = []
    @ObservationIgnored var reading: Set<BrowserItem.ID> = []
    @ObservationIgnored var pendingAll: [DirectoryListing]?
    @ObservationIgnored var pendingExclusions: Set<Int> = []
    @ObservationIgnored var pageTask: Task<Void, Never>?
    @ObservationIgnored var pages: [ObjectIdentifier: Set<Int>] = [:]
    @ObservationIgnored var pins: [ObjectIdentifier: [Int: BrowserItem]] = [:]
    @ObservationIgnored var update: Task<Void, Never>?
    var rows = Rows()
    var expanded: Set<BrowserItem.ID> = []
    var loading: Set<BrowserItem.ID> = []
    var failures: [BrowserItem.ID: String] = [:]
    var progress: Int?

    func rememberSubtree(_ root: BrowserItem.ID) {
        let children = Dictionary(grouping: branches.values, by: \.parent)
        var pending = [root]
        while let id = pending.popLast(), let branch = branches[id] {
            guard branch.listing != nil else { continue }
            var record = Remembered(parent: branch.parent, location: branch.location)
            for child in children[id] ?? [] {
                // A manual or restored disclosure can still be loading. Do
                // not remember failed reads or unvisited recursive work.
                guard child.listing != nil || (!child.recursive && loading.contains(child.item.id)),
                      let row = rows[child.item.id] else { continue }
                record.children[child.item.id] = (child.location, row.localIndex)
                pending.append(child.item.id)
            }
            remembered[id] = record
        }
    }

    func forgetSubtree(_ root: BrowserItem.ID) {
        guard !remembered.isEmpty else { return }
        var children = Dictionary(grouping: remembered.keys, by: { remembered[$0]?.parent })
        for (id, branch) in branches where remembered[id] == nil {
            children[branch.parent, default: []].append(id)
        }
        var pending = [root]
        while let id = pending.popLast() {
            remembered[id] = nil
            pending.append(contentsOf: children.removeValue(forKey: id) ?? [])
        }
    }

    func remove(_ id: BrowserItem.ID) {
        if let branch = branches.removeValue(forKey: id) {
            branch.cancel()
            branch.listing = nil
            branch.pinnedFolders = [:]
        }
        watched.removeAll { $0 == id }
        reading.remove(id)
        expanded.remove(id)
        failures[id] = nil
        loading.remove(id)
    }

    func reset() {
        for branch in branches.values { branch.cancel() }
        pageTask?.cancel()
        update?.cancel()
        update = nil
        queue = []
        branches = [:]
        pendingAll = nil
        pages = [:]
        pins = [:]
        rows = Rows()
        reading = []
        watched = []
        loading = []
        expanded = []
        failures = [:]
        progress = nil
    }
}

extension BrowserState {
    var outlineEnabled: Bool {
        presentedKind == .list && viewSource != nil && collectionID == nil &&
        !(groupSpec.isGrouped && canSortAndGroupLocally)
    }

    var outlineActive: Bool { !outline.expanded.isEmpty && outlineEnabled }
    var outlineCount: Int { outlineActive ? outline.rows.count : (listing.total ?? rootItems.count) }
    var outlineProgress: Int? { outline.progress }

    func outlineIndex(of id: BrowserItem.ID) -> Int? {
        if outlineActive { return outline.rows.positions[id] }
        if listing.version != nil { return listing.index(of: id) }
        return rootItems.firstIndex { $0.id == id }
    }

    func outlineDepth(of id: BrowserItem.ID) -> Int { outline.rows[id]?.depth ?? 0 }
    func outlineParent(of id: BrowserItem.ID) -> BrowserItem? { outline.rows[id]?.parent }

    func parentDirectory(of item: BrowserItem) -> FolioResource? {
        outlineParent(of: item.id)?.resource ?? directory?.resource
    }

    func outlineLocation(_ item: BrowserItem) -> BrowserLocation? {
        if isLive { return item.destination }
        return SampleDirectorySource.places.first { item.id == "folder-\($0.location.id)" }?.location
    }

    func canExpand(_ item: BrowserItem) -> Bool {
        guard outlineEnabled, item.kind == .directory, let location = outlineLocation(item) else { return false }
        if isLive {
            guard item.resource?.capabilities.list == true,
                  location.fileLocation?.address.local.kind == .directory,
                  location.fileLocation?.source == currentLocation?.fileLocation?.source else { return false }
        }
        guard currentLocation != location else { return false }
        var parent = outlineParent(of: item.id)
        while let ancestor = parent {
            if ancestor.id == item.id || outlineLocation(ancestor) == location { return false }
            parent = outlineParent(of: ancestor.id)
        }
        return true
    }

    func isExpanded(_ item: BrowserItem) -> Bool { outline.expanded.contains(item.id) }
    func isExpanding(_ item: BrowserItem) -> Bool { outline.loading.contains(item.id) }
    func outlineError(_ item: BrowserItem) -> String? { outline.failures[item.id] }

    /// Each branch owns the original local row numbers from the listing.
    /// Splicing a child into the projection never changes the indices used for paging.
    func projectOutline() {
        guard outlineActive else { return }
        typealias Frame = (listing: DirectoryListing, parent: BrowserItem?, depth: Int,
                           entries: [(Int, BrowserItem)], next: Int, offset: Int, total: Int)
        var rows = BrowserOutlineState.Rows()
        let pins = outline.pins
        func level(_ source: DirectoryListing, _ parent: BrowserItem?, depth: Int) -> Frame {
            rows.listings.append(source)
            let items: [(Int, BrowserItem)]
            if let window = source.snapshot?.window {
                var resident = pins[ObjectIdentifier(source)] ?? [:]
                if let parent, let branch = outline.branches[parent.id] {
                    resident.merge(branch.pinnedFolders) { _, new in new }
                }
                for (start, page) in window.blocks {
                    for (offset, item) in page.enumerated() { resident[start + offset] = item }
                }
                items = resident.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            } else {
                let raw = source.snapshot?.items ?? []
                let ordered: [BrowserItem]
                if parent == nil { ordered = rootItems }
                else if !isLive {
                    ordered = sortSpec.apply(to: raw.filter {
                        (showsHiddenItems || !$0.isHidden) && matchesTag($0) &&
                            (isQuickFind || matchRanges(for: $0) != nil)
                    })
                } else { ordered = canSortAndGroupLocally ? sortSpec.apply(to: raw) : raw }
                items = ordered.enumerated().map { ($0.offset, $0.element) }
            }
            return (source, parent, depth, items, 0, 0, source.total ?? items.count)
        }
        var stack = [level(listing, nil, depth: 0)]
        var visible = Set<BrowserItem.ID>()
        while var frame = stack.popLast() {
            let next = frame.next < frame.entries.count ? frame.entries[frame.next].0 : frame.total
            if frame.offset < next {
                let end = rows.count + next - frame.offset
                rows.gaps.append(.init(range: rows.count..<end, localStart: frame.offset, listing: frame.listing))
                rows.count = end
            }
            guard frame.next < frame.entries.count else {
                // The subtree ends after its last gap, including unloaded pages.
                if let parent = frame.parent, let index = rows.positions[parent.id] {
                    rows.descendants[parent.id] = (index + 1)..<rows.count
                }
                continue
            }
            let (index, item) = frame.entries[frame.next]
            frame.next += 1
            frame.offset = index + 1
            stack.append(frame)
            let row = BrowserOutlineState.Row(item: item, depth: frame.depth, parent: frame.parent, localIndex: index)
            rows.byPosition[rows.count] = row
            rows.positions[item.id] = rows.count
            rows.items.append(item)
            rows.count += 1
            guard let branch = outline.branches[item.id], branch.parent == frame.parent?.id,
                  branch.location == outlineLocation(item), visible.insert(item.id).inserted,
                  let child = branch.listing else { continue }
            stack.append(level(child, item, depth: frame.depth + 1))
        }
        for id in outline.expanded.subtracting(visible) { outline.remove(id) }
        if selectedIDs.contains(where: { id in
            guard let old = outline.rows[id], let next = rows[id] else { return false }
            return old.item.resource?.address != next.item.resource?.address
        }) {
            markOutlineSelectionStale()
        }
        outline.rows = rows
        let active = Set(rows.listings.map(ObjectIdentifier.init))
        outline.pins = pins.filter { active.contains($0.key) }
    }

    @MainActor
    func setExpanded(_ expanded: Bool, item: BrowserItem, recursive: Bool = false) {
        guard requestID == nil, canExpand(item), let location = outlineLocation(item),
              let position = outlineIndex(of: item.id), self.item(at: position)?.id == item.id else { return }
        if recursive { outline.forgetSubtree(item.id) }
        if !expanded {
            guard isExpanded(item) else { return }
            if !recursive { outline.rememberSubtree(item.id) }
            outline.remove(item.id)
            projectOutline()
            outlineDidChange(collapse: item)
            pumpOutline()
            return
        }
        let parent = outlineParent(of: item.id)
        let branch = outline.branches[item.id] ?? BrowserOutlineState.Branch(item, at: location, parent: parent?.id)
        if outline.branches[item.id] == nil {
            let localIndex = outline.rows[item.id]?.localIndex ?? position
            let source = parent.flatMap { outline.branches[$0.id]?.listing } ?? listing
            if source.version != nil {
                outline.pins[ObjectIdentifier(source), default: [:]][localIndex] = item
            }
            let first = !outlineActive
            if first { startOutline() }
            outline.branches[item.id] = branch
            outline.expanded.insert(item.id)
            // A pending child has no rows yet. Only the first disclosure
            // needs to seed the projection with the current root rows.
            if first { projectOutline() }
        }
        if recursive { outline.progress = outline.progress ?? 0 }
        enqueueOutline(branch, recursive: recursive)
        pumpOutline()
    }

    func stopExpanding() {
        guard outline.progress != nil else { return }
        for (id, branch) in outline.branches where branch.recursive {
            branch.reader?.cancel()
            branch.reader = nil
            branch.recursive = false
            outline.loading.remove(id)
            outline.reading.remove(id)
            if branch.listing == nil { outline.remove(id) }
        }
        outline.queue.removeAll { outline.branches[$0.item.id] !== $0 }
        outline.progress = nil
        if outline.expanded.isEmpty { outlineDidChange() } else { projectOutline() }
    }

    @MainActor
    func refreshExpandedDirectories() {
        for branch in outline.branches.values where branch.listing != nil {
            enqueueOutline(branch, recursive: false)
        }
        pumpOutline()
    }

    @MainActor
    func refreshOutlineDirectory(_ location: BrowserLocation, reveal: FolioResource? = nil, observingChanges: Bool = false) {
        guard let branch = outline.branches.values.first(where: { $0.location == location }) else { return }
        if let reveal { branch.reveal = reveal }
        branch.observingChanges = branch.observingChanges || observingChanges
        enqueueOutline(branch, recursive: false)
        pumpOutline()
    }
}
