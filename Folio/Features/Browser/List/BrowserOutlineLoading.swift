import Foundation

extension BrowserState {
    typealias OutlineBranch = BrowserOutlineState.Branch

    @MainActor
    func enqueueOutline(_ branch: OutlineBranch, recursive: Bool) {
        branch.recursive = recursive || branch.recursive
        let id = branch.item.id
        if outline.loading.insert(id).inserted {
            outline.queue.append(branch)
        }
    }

    /// Breadth-first work, shared by manual and recursive expansion. A branch
    /// object is its generation token, including when a path is reused.
    @MainActor
    func pumpOutline() {
        while outline.reading.count < 3, let branch = outline.queue.popFirst() {
            let id = branch.item.id
            guard outline.branches[id] === branch, outline.loading.contains(id),
                  outline.reading.insert(id).inserted else { continue }
            outline.failures[id] = nil
            branch.observer?.cancel()
            branch.observer = nil
            outline.watched.removeAll { $0 == id }
            let observingChanges = branch.observingChanges
            branch.observingChanges = false
            branch.reader = Task { @MainActor [weak self, weak branch] in
                guard let self, let branch, !Task.isCancelled else { return }
                do {
                    let loaded = try await readOutline(branch, observingChanges: observingChanges)
                    let pins = try await revalidatedOutlinePins(in: loaded, parent: id)
                    try Task.checkCancellation()
                    guard outline.branches[id] === branch else { return }
                    let source = DirectoryListing(loaded)
                    if !pins.isEmpty { outline.pins[ObjectIdentifier(source)] = pins }
                    branch.listing = source
                    branch.pinnedFolders = [:]
                    if branch.recursive {
                        try await queueDescendants(of: branch, in: loaded)
                    } else if let saved = outline.remembered.removeValue(forKey: id),
                              saved.parent == branch.parent, saved.location == branch.location,
                              !saved.children.isEmpty {
                        let items = loaded.window == nil ? loaded.items : Array(pins.values)
                        for item in items {
                            guard let child = saved.children[item.id], child.location == outlineLocation(item),
                                  canExpand(item), outline.branches[item.id] == nil else { continue }
                            let restored = OutlineBranch(item, at: child.location, parent: id)
                            outline.branches[item.id] = restored
                            outline.expanded.insert(item.id)
                            enqueueOutline(restored, recursive: false)
                        }
                    }
                    try Task.checkCancellation()
                    guard outline.branches[id] === branch else { return }
                    observeOutline(branch)
                } catch {
                    guard !Task.isCancelled, outline.branches[id] === branch else { return }
                    branch.listing = nil
                    branch.pinnedFolders = [:]
                    outline.failures[id] = error.localizedDescription
                }
                let recursive = branch.recursive
                if recursive, let count = outline.progress { outline.progress = count + 1 }
                branch.recursive = false
                branch.reader = nil
                outline.reading.remove(id)
                outline.loading.remove(id)
                let reveal = branch.reveal
                branch.reveal = nil
                if recursive, !outline.queue.isEmpty {
                    scheduleOutlineUpdate()
                } else {
                    commitOutlineUpdate()
                }
                if let reveal, let item = branch.listing?.snapshot?.items.first(where: {
                    $0.resource?.id == reveal.id && $0.resource?.address == reveal.address
                }) {
                    select([item.id], focus: item.id)
                    revealID = item.id
                }
                pumpOutline()
            }
        }
        if outline.reading.isEmpty && outline.queue.isEmpty { outline.progress = nil }
    }

    @MainActor
    private func readOutline(_ branch: OutlineBranch, observingChanges: Bool) async throws -> BrowserDirectory {
        let location = branch.location
        if let source = outlineSource {
            return try source.directory(at: location)
        }
        guard let client = outlineClient else { throw DirectoryFailure(.stale) }
        var query = DirectoryQuery(location: location, ascending: isAscending, text: filterQuery,
                                   locate: isQuickFind, excludeHidden: !showsHiddenItems, options: filterOptions,
                                   visibility: visibility)
        if let output = branch.reveal, let events = client as? any DirectoryEventClient {
            query.startRow = try await query.row(of: output, using: events) ?? 0
        }
        let loaded: BrowserDirectory
        if observingChanges, let local = client as? LocalDirectorySource {
            do {
                loaded = try await local.list(query, observingChanges: true, reusing: nil)
            } catch let failure as DirectoryFailure where failure.code == .staleResult {
                loaded = try await local.list(query, observingChanges: true, reusing: nil)
            }
        } else {
            loaded = try await client.list(query)
        }
        guard loaded.location == location, loaded.resource?.id == branch.item.resource?.id,
              loaded.resource?.address == branch.item.resource?.address else { throw DirectoryFailure(.stale) }
        return loaded
    }

    /// A refresh returns a new version and only the landing block. Search
    /// that version for the same identities, trying their old blocks first.
    /// A missing row must not be mistaken for an evicted one, or vice versa.
    @MainActor
    func revalidatedOutlinePins(in loaded: BrowserDirectory, parent: BrowserItem.ID?) async throws -> [Int: BrowserItem] {
        guard let window = loaded.window, let client = outlineClient as? any DirectoryEventClient else { return [:] }
        var wanted = Set<BrowserItem.ID>()
        var preferred = Set<Int>()
        if let parent, let branch = outline.branches[parent], branch.listing == nil {
            guard let saved = outline.remembered[parent], saved.parent == branch.parent,
                  saved.location == loaded.location else { return [:] }
            for (id, child) in saved.children {
                wanted.insert(id)
                if child.row < window.total { preferred.insert(DirectoryWindow.start(child.row)) }
            }
        } else {
            for id in selectedIDs.union(outline.expanded) {
                guard let row = outline.rows[id], row.parent?.id == parent else { continue }
                wanted.insert(id)
                if row.localIndex < window.total { preferred.insert(DirectoryWindow.start(row.localIndex)) }
            }
        }
        guard !wanted.isEmpty else { return [:] }
        var reader = try OutlinePageReader(window, loaded)
        var pins: [Int: BrowserItem] = [:]
        let rest = stride(from: 0, to: window.total, by: DirectoryWindow.size).filter { !preferred.contains($0) }
        for start in preferred.sorted() + rest {
            try Task.checkCancellation()
            let rows: [BrowserItem]
            if let cached = window.blocks[start] { rows = cached }
            else { rows = try await reader.block(at: start, using: client) }
            for (index, item) in rows.enumerated() where wanted.remove(item.id) != nil {
                pins[start + index] = item
            }
            if wanted.isEmpty { break }
        }
        return pins
    }

    /// Keep just directory anchors when walking off-screen pages. File pages
    /// are still fetched on demand by the viewport or an explicit selection.
    @MainActor
    private func queueDescendants(of branch: OutlineBranch, in loaded: BrowserDirectory) async throws {
        var ancestry: Set<BrowserItem.ID> = [branch.item.id]
        var parent = branch.parent
        while let id = parent, ancestry.insert(id).inserted { parent = outline.branches[id]?.parent }
        func append(_ items: [BrowserItem], at offset: Int) {
            for (i, item) in items.enumerated() where item.kind == .directory {
                guard !ancestry.contains(item.id), canExpand(item), let location = outlineLocation(item) else { continue }
                if loaded.window != nil { branch.pinnedFolders[offset + i] = item }
                let child = outline.branches[item.id] ?? OutlineBranch(item, at: location, parent: branch.item.id)
                guard child.parent == branch.item.id else { continue }
                outline.branches[item.id] = child
                outline.expanded.insert(item.id)
                enqueueOutline(child, recursive: true)
            }
        }
        if let window = loaded.window, let client = outlineClient as? any DirectoryEventClient {
            var source = try OutlinePageReader(window, loaded)
            for start in stride(from: 0, to: window.total, by: DirectoryWindow.size) {
                let entries: [BrowserItem]
                if let cached = window.blocks[start] { entries = cached }
                else { entries = try await source.block(at: start, using: client) }
                try Task.checkCancellation()
                append(entries, at: start)
                if start == 0 { scheduleOutlineUpdate() }
            }
        } else {
            append(loaded.items, at: 0)
        }
    }

    @MainActor
    private func scheduleOutlineUpdate() {
        guard outline.update == nil else { return }
        outline.update = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            guard let self, !Task.isCancelled else { return }
            commitOutlineUpdate()
        }
    }

    private func commitOutlineUpdate() {
        outline.update?.cancel()
        outline.update = nil
        projectOutline()
        outlineDidChange()
    }

    @MainActor
    private func observeOutline(_ branch: OutlineBranch) {
        guard let client = outlineClient as? any DirectoryEventClient,
              let target = branch.location.fileLocation, let cursor = branch.listing?.snapshot?.cursor else { return }
        // Bound subscriptions while walking large trees. Revisit unwatched
        // branches when their rows scroll back into the viewport.
        guard branch.observer == nil, outline.watched.count < BrowserOutlineState.observerLimit else { return }
        outline.watched.append(branch.item.id)
        branch.observer = Task { @MainActor [weak self, weak branch] in
            do {
                try await client.observe(target, after: cursor) { _ in
                    guard let self, let branch, !Task.isCancelled,
                          self.outline.branches[branch.item.id] === branch else { return false }
                    self.refreshOutlineDirectory(branch.location, observingChanges: true)
                    return false
                }
            } catch {
                guard let self, let branch, !Task.isCancelled, outline.branches[branch.item.id] === branch else { return }
                branch.observer = nil
                outline.watched.removeAll { $0 == branch.item.id }
                if (error as? DirectoryFailure)?.code == .staleResult {
                    refreshOutlineDirectory(branch.location, observingChanges: true)
                } else {
                    outline.failures[branch.item.id] = error.localizedDescription
                }
            }
        }
    }

    @MainActor
    func showOutlineRows(_ range: Range<Int>) {
        guard let client = outlineClient as? any DirectoryEventClient else { return }
        // Prioritise parents of visible items. Reattaching at the saved
        // cursor replays intervening events or asks for a fresh listing.
        var wanted = Set<BrowserItem.ID>()
        for row in range {
            guard let entry = outline.rows.byPosition[row] else { continue }
            if let parent = entry.parent { wanted.insert(parent.id) }
            if isExpanded(entry.item) { wanted.insert(entry.item.id) }
            if wanted.count >= BrowserOutlineState.observerLimit { break }
        }
        for id in wanted {
            guard let branch = outline.branches[id], branch.observer == nil, branch.reader == nil,
                  branch.listing?.snapshot?.cursor != nil else { continue }
            if outline.watched.count == BrowserOutlineState.observerLimit {
                guard let index = outline.watched.firstIndex(where: { !wanted.contains($0) }) else { break }
                let retired = outline.watched.remove(at: index)
                outline.branches[retired]?.observer?.cancel()
                outline.branches[retired]?.observer = nil
            }
            observeOutline(branch)
        }
        var requests: [ObjectIdentifier: Set<Int>] = [:]
        for gap in outline.rows.gaps where range.overlaps(gap.range) {
            let missing = range.clamped(to: gap.range)
            let start = gap.localStart + missing.lowerBound - gap.range.lowerBound
            for offset in stride(from: DirectoryWindow.start(start), to: start + missing.count, by: DirectoryWindow.size) {
                requests[ObjectIdentifier(gap.listing), default: []].insert(offset)
            }
        }
        guard requests != outline.pages else { return }
        outline.pages = requests
        outline.pageTask?.cancel()
        let listings = outline.rows.listings.filter { requests[ObjectIdentifier($0)] != nil }
        outline.pageTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for source in listings {
                guard let offsets = requests[ObjectIdentifier(source)], let snapshot = source.snapshot,
                      let window = snapshot.window else { continue }
                do {
                    var reader = try OutlinePageReader(window, snapshot)
                    for start in offsets.sorted() {
                        let page = try await reader.block(at: start, using: client)
                        guard !Task.isCancelled, outlineActive else { return }
                        let keys = source.snapshot?.window?.blocks.keys.sorted { abs($0 - start) < abs($1 - start) } ?? []
                        try source.install(page, at: start, keeping: Array(keys.prefix(DirectoryWindow.capacity - 1)))
                    }
                    commitOutlineUpdate()
                } catch {
                    guard !Task.isCancelled else { return }
                    if source === listing { retryLoad() }
                    else { refreshOutlineDirectory(snapshot.location) }
                }
            }
            outline.pages = [:]
        }
    }
}

/// A wide tree can evict one version just by opening its siblings. A replacement
/// page is interchangeable only when the listing still has the exact same
/// directory at the same event cursor, with the same query and result size.
struct OutlinePageReader {
    private var reader: DirectoryBlockSource
    private let window: DirectoryWindow
    private let directory: BrowserDirectory

    init(_ window: DirectoryWindow, _ directory: BrowserDirectory) throws {
        self.window = window
        self.directory = directory
        reader = try DirectoryBlockSource(window, directory)
    }

    @MainActor
    mutating func block(at offset: Int, using client: any DirectoryEventClient) async throws -> [BrowserItem] {
        do {
            return try await reader.block(at: offset, using: client)
        } catch let failure as DirectoryFailure where failure.code == .staleResult {
            try Task.checkCancellation()
            guard let cursor = directory.cursor else { throw failure }
            var query = window.query
            query.startRow = offset
            query.selectionRows = []
            let refreshed = try await client.list(query)
            guard refreshed.location == directory.location, refreshed.resource == directory.resource,
                  refreshed.cursor == cursor, refreshed.hiddenCount == directory.hiddenCount,
                  let replacement = refreshed.window, replacement.total == window.total,
                  let block = replacement.blocks[offset] else { throw failure }
            reader = try DirectoryBlockSource(replacement, refreshed)
            return block
        }
    }
}
