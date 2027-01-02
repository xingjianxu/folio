import Foundation
import Observation
import os
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct DirectoryWindowTests {
    /// A million logical rows, synthesised only for requested intervals.
    private final class Client: DirectoryEventClient {
        var requests: [DirectoryPageQuery] = []
        var path = "/fixture"
        var hold: Int?
        private(set) var held: CheckedContinuation<Void, Never>?
        private(set) var inFlight = 0
        private(set) var peak = 0
        private(set) var wasCancelled = false

        func release() {
            held?.resume()
            held = nil
        }

        var total = 1_000_000
        var limit = 1024
        var version: UInt64 = 1
        var beforeReply: (() async throws -> Void)?
        var location: FolioLocation {
            var value = FolioLocation()
            value.source.instanceID = "instance"
            value.source.sourceID = "local"
            value.address.local.kind = .directory
            value.address.local.path = Data(path.utf8)
            return value
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            try await firstWindow(query, at: location)
        }

        func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
            requests.append(request)
            inFlight += 1
            peak = max(peak, inFlight)
            defer { inFlight -= 1 }
            var page = FolioDirectoryPage()
            page.directory.id.source = location.source
            page.directory.id.objectID = "directory"
            page.directory.address = location.address
            page.version = version
            page.total = Int64(total)
            page.offset = min(request.window.offset, page.total)
            page.eventCursor.streamID = Data(repeating: 1, count: 16)
            page.eventCursor.sequence = version
            if request.query.mode == .locate && !request.query.text.isEmpty {
                page.locatedIndex = page.total / 2
            }
            let start = Int(page.offset)
            let end = min(total, start + min(limit, Int(request.window.limit)))
            page.entries = (start..<end).map { index in
                var entry = FolioDirectoryEntry()
                let row = request.order == .ascending ? index : total - 1 - index
                entry.resource.id.source = location.source
                entry.resource.id.objectID = "\(row)"
                entry.resource.displayName = "Item \(row)"
                entry.resource.address.local.kind = .file
                entry.resource.address.local.path = Data("\(path)/\(row)".utf8)
                return entry
            }
            // Simulate a pending read finishing after cancellation.
            if hold == start {
                hold = nil
                await withCheckedContinuation { held = $0 }
                wasCancelled = Task.isCancelled
            }
            try await beforeReply?()
            return page
        }

        func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                     receive: (DirectoryChange) async throws -> Bool) async throws {
            version += 1
            _ = try await receive(.contents)
        }
    }

    #if os(macOS)
    @Test func nativeColumnFitMeasuresOnlyResidentRows() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        let listing = state.listing
        let before = client.requests.count
        let loaded = try #require(listing.snapshot?.items.count)
        let enabled = state.viewConfiguration.listColumns
        let plan = BrowserListLayout(width: 720, columns: enabled, split: false, automatic: true)
        let columns = FileTableLayout(browser: state, plan: plan, enabled: enabled)
        let table = BrowserOutline()
        table.configure(multiple: true)
        defer {
            table.delegate = nil
            table.dataSource = nil
        }
        let display = NativeFileTable(browser: state, viewport: BrowserViewport(), listing: listing,
                                      items: [], groups: nil, outline: nil, label: "分页",
                                      metrics: .init(rowHeight: 20, spacing: 0), columns: columns) { _ in AnyView(EmptyView()) }
        table.update(display)
        #expect(table.numberOfRows == client.total)
        #expect(!columns.sortable)
        for (index, column) in table.tableColumns.enumerated() {
            let width = table.outlineView(table, sizeToFitWidthOfColumn: index)
            #expect((column.minWidth...column.maxWidth).contains(width))
        }
        #expect(client.requests.count == before)
        #expect(listing.snapshot?.items.count == loaded && loaded < client.total)
    }

    @Test func nativeTableSyncsVirtualSelectionWhenNewPagedBlockArrives() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        let listing = state.listing
        let enabled = state.viewConfiguration.listColumns
        let plan = BrowserListLayout(width: 720, columns: enabled, split: false, automatic: true)
        let columns = FileTableLayout(browser: state, plan: plan, enabled: enabled)
        let table = BrowserOutline()
        table.configure(multiple: true)
        defer {
            table.delegate = nil
            table.dataSource = nil
        }
        BrowserCommand.selectAll.perform(in: CommandContext(browser: state))
        let display = NativeFileTable(browser: state, viewport: BrowserViewport(), listing: listing,
                                      items: [], groups: nil, outline: nil, label: "分页",
                                      metrics: .init(rowHeight: 20, spacing: 0), columns: columns) { _ in AnyView(EmptyView()) }
        table.update(display)
        #expect(table.selectedRowIndexes.contains(0))
        #expect(!table.selectedRowIndexes.contains(500_000))

        state.showRows(500_000..<500_020, now: 1)
        await state.prefetch()
        try await wait { table.selectedRowIndexes.contains(500_000) }
    }
    #endif

    @Test func pageArrivalAndEvictionInvalidateOnlyAffectedBlocks() async throws {
        let state = BrowserState(client: Client())
        await state.loadPending()
        let neighbor = BrowserState(columnOf: state)
        let listing = state.listing
        let first = try #require(state.item(at: 12))
        BrowserCommand.selectAll.perform(in: CommandContext(browser: state))
        #expect(state.isSelected(first.id))
        let changes = OSAllocatedUnfairLock(initialState: Set<String>())
        func track(_ key: String, _ read: () -> Void) {
            withObservationTracking(read) { changes.withLock { _ = $0.insert(key) } }
        }
        track("structure") {
            _ = state.matchCount
            _ = state.listing.warning
            _ = state.listing.locatedID
        }
        track("selection") { _ = state.isSelected(first.id) }
        track("first") { _ = state.item(at: 12) }
        track("next") { _ = state.item(at: 135) }
        track("distant") { _ = state.item(at: 500_000) }
        track("snapshot") { _ = state.visibleItems }
        #expect(state.item(at: 135) == nil)
        state.showRows(0..<10, now: 1)
        await state.prefetch()
        #expect(changes.withLock { $0 } == ["next", "snapshot"])
        #expect(state.item(at: 135)?.name == "Item 135")
        #expect(neighbor.item(at: 135) == nil)
        #expect(listing === state.listing)
        changes.withLock { $0.removeAll() }
        state.showRows(500_000..<500_010, now: 2)
        await state.prefetch()
        #expect(changes.withLock { $0 } == ["first", "selection", "distant"])
        #expect(state.item(at: 12) == nil)
        #expect(neighbor.item(at: 12)?.name == "Item 12")
        #expect(state.item(at: 500_000)?.name == "Item 500000")
        state.reverseSortOrder()
        await state.loadPending()
        #expect(changes.withLock { $0.contains("structure") })
        #expect(listing !== state.listing)
    }

    @Test func pagedBlockArrivalDoesNotInvalidateListingMetadataOrShellChromeObservations() async throws {
        let state = BrowserState(client: Client())
        await state.loadPending()
        let listing = state.listing
        let changed = OSAllocatedUnfairLock(initialState: Set<String>())
        func track(_ key: String, _ read: () -> Void) {
            withObservationTracking(read) { changed.withLock { _ = $0.insert(key) } }
        }
        track("listing.hasDirectory") { _ = state.listing.hasDirectory }
        track("listing.name") { _ = state.listing.name }
        track("listing.warning") { _ = state.listing.warning }
        track("listing.collection") { _ = state.listing.collection }
        track("listing.resource") { _ = state.listing.resource }
        track("listing.hiddenCount") { _ = state.listing.hiddenCount }
        track("context.hasDirectory") { _ = CommandContext(browser: state).hasDirectory }
        track("adaptationRequest") { _ = state.adaptationRequest(.shared) }
        track("tabTitle") { _ = state.tabTitle }
        track("canShowFlat") { _ = state.canShowFlat }
        track("sidebarShowsHidden") { _ = state.sidebarShowsHidden(using: .init()) }
        track("hiddenCount") { _ = state.hiddenCount }

        state.showRows(500_000..<500_010, now: 1)
        await state.prefetch()
        #expect(listing === state.listing)
        #expect(state.item(at: 500_000)?.name == "Item 500000")
        #expect(changed.withLock { $0 }.isEmpty)

        // Replacing the directory does invalidate metadata observations.
        state.reverseSortOrder()
        await state.loadPending()
        #expect(listing !== state.listing)
        let afterReplace = changed.withLock { $0 }
        #expect(afterReplace.contains("listing.hasDirectory"))
        #expect(afterReplace.contains("listing.name"))
        #expect(afterReplace.contains("context.hasDirectory"))
        #expect(afterReplace.contains("tabTitle"))
        #expect(afterReplace.contains("listing.resource"))
        // `Client` does not conform to `FlatDirectoryClient`, so `canShowFlat`
        // short-circuits before reading `listing.resource` (verified above).
    }

    @Test func galleryRetainsEvictedLeadButDropsItWhenTheResultChanges() async throws {
        let client = Client()
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.viewKind = .gallery
        let first = try #require(browser.item(at: 0))
        browser.focusRow(first.id)
        browser.showRows(999_980..<1_000_000)
        await browser.prefetch()
        #expect(browser.item(at: 0) == nil)
        #expect(browser.galleryItem(in: browser.visibleItems)?.id == first.id)
        let last = try #require(browser.item(at: 999_999))
        browser.focusRow(last.id)
        #expect(browser.galleryItem(in: browser.visibleItems)?.name == "Item 999999")
        client.total = 10
        client.version += 1
        browser.retryLoad()
        #expect(browser.galleryItem(in: browser.visibleItems) == nil)
        await browser.loadPending()
        #expect(browser.directory?.window == nil)
        #expect(browser.visibleItems.count == client.total)
        #expect(browser.galleryItem(in: browser.visibleItems) == nil)
    }

    @Test func gridKeepsEvictedIDsAndVirtualSelectionsOnTheSameVersion() async throws {
        let client = Client()
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let source = try #require(browser.viewSource)
        let first = try #require(browser.item(at: 0))
        browser.select([first.id])
        browser.showRows(999_980..<1_000_000)
        await browser.prefetch()
        #expect(browser.item(at: 0) == nil)
        let last = try #require(browser.item(at: 999_999))
        let reads = client.requests.count
        var next = browser.viewConfiguration
        next.kind = .grid
        #expect(browser.applyViewConfiguration(next, for: source))
        #expect(browser.arrangementAnchor == first.id)
        #expect(browser.selectedRows[0]?.id == first.id)
        browser.useSelectionTool(.all)
        browser.selectGridItem(last, in: browser.visibleItems, toggle: true, anchor: nil)
        next.kind = .compact
        #expect(browser.applyViewConfiguration(next, for: source))
        #expect(browser.resultSelection?.excluded == [999_999])
        #expect(browser.selectedCount == 999_999)
        #expect(browser.requestID == nil && client.requests.count == reads)
        #expect(browser.directory?.window?.version == client.version)
    }

    @Test func selectAllAtCacheCapacityRevalidatesEveryPageAndNeverUsesPartOfALargerResult() async throws {
        let client = Client()
        client.total = DirectoryWindow.size * DirectoryWindow.capacity
        let browser = BrowserState(client: client)
        let context = CommandContext(browser: browser)
        await browser.loadPending()
        #expect(client.requests.count == 1)
        let original = try #require(browser.item(at: 0))
        browser.select([original.id])
        BrowserCommand.selectAll.perform(in: context)
        client.version += 1
        await browser.prefetch()
        #expect(browser.selectedIDs == [original.id])
        #expect(browser.requestID != nil)
        await browser.loadPending()
        #expect(browser.directory?.window?.version == client.version)
        BrowserCommand.selectAll.perform(in: context)
        #expect(browser.pendingSelection == .all)
        await browser.prefetch()
        #expect(browser.visibleItems.count == client.total)
        let all = browser.selectedIDs
        #expect(all.count == client.total)
        browser.useSelectionTool(.invert)
        #expect(browser.selectedIDs.isEmpty)
        browser.reverseSortOrder()
        await browser.loadPending()
        browser.useSelectionTool(.undo)
        await browser.prefetch()
        #expect(browser.selectedIDs == all)
        #expect(browser.selectedRows[0]?.name == "Item 767")
        browser.select([])
        client.total += 1
        browser.retryLoad()
        await browser.loadPending()
        let first = try #require(browser.visibleItems.first)
        browser.select([first.id])
        #expect(BrowserCommand.selectAll.isAvailable(in: context))
        #expect(!SelectionTool.invert.isAvailable(in: browser))
        BrowserCommand.selectAll.perform(in: context)
        browser.useSelectionTool(.invert)
        #expect(browser.selectedCount == client.total)
        #expect(browser.selectedIDs.isEmpty)
        #expect(browser.selectedItems.isEmpty)
        #expect(browser.isSelected(first.id))
        #expect(browser.visibleItems.count == DirectoryWindow.size)
    }

    @Test func millionRowSelectionOnlySendsExceptionsAndDoesNotSurviveANewVersion() async throws {
        let client = Client()
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let first = try #require(browser.item(at: 0))
        let context = CommandContext(browser: browser)
        browser.selectionMode = .checkbox
        BrowserCommand.selectAll.perform(in: context)
        #expect(client.requests.count == 1)
        #expect(browser.pendingSelection == nil)
        browser.setChecked(false, for: first.id)
        #expect(!browser.isSelected(first.id))
        browser.selectionMode = .professional
        browser.showRows(999_980..<1_000_000)
        await browser.prefetch()
        #expect(browser.item(at: 0) == nil)
        let last = try #require(browser.item(at: 999_999))
        browser.focusRow(last.id)
        #expect(browser.isSelected(last.id))
        browser.toggleFocusedSelection()
        browser.selectionMode = .standard
        let result = try #require(browser.resultSelection)
        #expect(result.count == 999_998)
        #expect(BrowserSummary(browser: browser).selectedCount == result.count)
        #expect(!browser.selectedPositions.contains(999_999))
        let action = FileAction.transferResult(.move, result, to: BrowserLocation(client.location))
        let request = try action.request(in: "instance")
        #expect(request.sources.isEmpty)
        #expect(request.resultSelection.version == client.version)
        #expect(request.resultSelection.excludedRows == [0, 999_999])
        #expect(try JSONEncoder().encode(request).count < 1024)
        #expect(client.requests.count <= 4)
        #expect(!BrowserCommand.delete.isAvailable(in: context))
        #expect(BrowserCommand.clearSelection.isAvailable(in: context))
        browser.selectionMode = .professional
        var stroke = try #require(SelectionStroke(browser: browser, row: 999_997))
        stroke.extend(to: 999_998, in: browser)
        #expect(browser.selectedCount == 999_996)
        BrowserCommand.clearSelection.perform(in: context)
        #expect(browser.selectedCount == 0)
        BrowserCommand.selectAll.perform(in: context)
        client.version += 1
        client.total += 1
        browser.retryLoad()
        await browser.loadPending()
        #expect(browser.resultSelection == nil)
        #expect(browser.selectedCount == 0)
        #expect(!result.matches(browser.directory))
    }

    @Test func filterChangeRetiresVirtualAndPendingSelections() async throws {
        let client = Client()
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.useSelectionTool(.all)
        let oldResult = try #require(browser.resultSelection)
        let restore = browser.selectionRestorer()
        browser.updateFilter("new")
        #expect(browser.resultSelection == nil)
        #expect(!browser.selectionIsCurrent)
        #expect(!SelectionTool.all.isAvailable(in: browser))
        await browser.loadPending()
        // The localFiles intentionally advertises the same total and version.
        #expect(browser.directory?.window?.version == oldResult.version)
        #expect(!oldResult.matches(browser.directory))
        restore()
        #expect(browser.selectedCount == 0)
        browser.useSelectionTool(.all)
        client.beforeReply = { throw DirectoryFailure(.invalidPattern) }
        browser.updateFilter("[")
        await browser.loadPending()
        #expect(browser.filterError != nil)
        #expect(browser.resultSelection == nil)
        #expect(!browser.selectionIsCurrent)
        #expect(!SelectionTool.all.isAvailable(in: browser))

        client.beforeReply = nil
        client.total = DirectoryWindow.size * 3
        browser.updateFilter("")
        await browser.loadPending()
        browser.useSelectionTool(.all)
        try #require(browser.pendingSelection == .all)
        client.beforeReply = {
            client.beforeReply = nil
            browser.updateFilter("another")
        }
        await browser.prefetch()
        #expect(browser.pendingSelection == nil)
        #expect(browser.selectedCount == 0)
        await browser.loadPending()
        #expect(browser.selectionIsCurrent)
        #expect(browser.selectedCount == 0)
    }

    @Test func manualSelectionCancelsPendingCrossPageSelection() async throws {
        let client = Client()
        client.total = DirectoryWindow.size * 3
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let next = try #require(browser.item(at: 2))
        client.beforeReply = {
            client.beforeReply = nil
            browser.select([next.id])
        }
        browser.useSelectionTool(.invert)
        await browser.prefetch()
        #expect(browser.pendingSelection == nil)
        #expect(browser.selectedIDs == [next.id])
        #expect(browser.visibleItems.count == DirectoryWindow.size)
    }

    @Test func jumpsEvictsAndKeepsSelectionOutsideTheCache() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        #expect(client.requests.count == 1)
        #expect(!client.requests[0].window.hasExpectedVersion)
        #expect(BrowserSummary(browser: state).visibleCount == client.total)
        let first = try #require(state.item(at: 0))
        state.select([first.id])
        for start in [500_000, 800_000, 30_000, 999_980] {
            let next = client.requests.count
            state.showRows(start..<(start + 20), now: 100)
            await state.prefetch()
            #expect(client.requests[next].window.offset == DirectoryWindow.start(start))
            #expect(state.item(at: start)?.name == "Item \(start)")
            #expect(state.item(at: start + 19)?.name == "Item \(start + 19)")
            #expect(state.visibleItems.count <= DirectoryWindow.capacity * DirectoryWindow.size)
            #expect(state.item(at: 0) == nil)
            #expect(state.selectedItems.map(\.id) == [first.id])
        }
        #expect(client.requests.dropFirst().allSatisfy { $0.window.expectedVersion == 1 })
        #expect(client.requests.count < 25)
    }

    @Test func restoringReadsFreshBlocksForTheViewportAndDistantSelection() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        let firstID = try #require(state.item(at: 0)?.id)
        state.select([firstID])
        state.showRows(500_000..<500_020)
        await state.prefetch()
        let saved = try #require(state.savedBrowser)
        client.requests.removeAll()
        client.version += 1
        let restored = BrowserState(client: client)
        restored.restore(saved)
        #expect(restored.visibleItems.isEmpty)
        await restored.loadPending()
        #expect(client.requests.first?.window.offset == Int64(DirectoryWindow.start(500_000)))
        #expect(restored.directory?.window?.version == client.version)
        #expect(restored.directory?.window?.initialRow == 500_000)
        #expect(restored.scrollAnchor == restored.item(at: 500_000)?.id)
        #expect(restored.selectedItems.map(\.id) == [firstID])
    }

    @Test func speedAndDirectionChooseNearBlocksAfterVisibleRows() async throws {
        let state = BrowserState(client: Client())
        await state.loadPending()
        let window = try #require(state.directory?.window)
        func offsets(_ delta: Int, _ elapsed: Double, latency: Double = 0.05) -> [Int] {
            window.plan(for: 500..<530, movement: delta, elapsed: elapsed, latency: latency).offsets
        }
        #expect(offsets(1, 1) == [384, 512, 640, 256])
        #expect(offsets(200, 0.01) == [384, 512, 640, 768, 896, 256])
        #expect(offsets(-200, 0.01) == [384, 512, 256, 128, 0, 640])
        #expect(offsets(100, 0.1, latency: 0.01) == [384, 512, 640, 256])
        #expect(offsets(100, 0.1, latency: 0.1) == [384, 512, 640, 768, 256])
        #expect(offsets(500, 0.01, latency: 0.5) == [384, 512, 640, 256])
    }

    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(ready())
    }

    @Test(arguments: [true, false])
    func reversedScrollDiscardsLateReply(fail: Bool) async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        client.hold = DirectoryWindow.start(900_000)
        state.showRows(900_000..<900_020)
        let previous = Task { await state.prefetch() }
        try await wait { client.held != nil }
        // The new view task must make progress before the obsolete read returns.
        state.showRows(256..<270)
        await state.prefetch()
        #expect(state.item(at: 256)?.name == "Item 256")
        client.beforeReply = { if fail { throw DirectoryFailure(.accessDenied) } }
        client.release()
        await previous.value
        try await wait { client.inFlight == 0 }
        #expect(client.wasCancelled)
        #expect(client.peak == 2)
        #expect(state.errorMessage == nil)
        #expect(state.item(at: 900_000) == nil)
        #expect(state.item(at: 256)?.name == "Item 256")
    }

    @Test func visibleBlocksLeadAndReuseReadsAcrossViewportChanges() async throws {
        // Start with the adjacent block suspended. Make it visible at two
        // speeds, turn back into it, or skip it for a distant landing.
        for (name, from, elapsed, rows) in [
            ("slow", 0, 1.0, 120..<140), ("fast", 0, 0.03, 128..<148),
            ("reverse", 256, 0.1, 128..<148), ("jump", 0, 0.01, 1020..<1040)
        ] {
            let client = Client()
            let state = BrowserState(client: client)
            await state.loadPending()
            let first = try #require(state.item(at: 0))
            state.select([first.id])
            client.hold = 128
            state.showRows(from..<(from + 20), now: 1)
            let previous = Task { await state.prefetch() }
            try await wait { client.held != nil }
            let next = client.requests.count
            let visible = Set(rows.map(DirectoryWindow.start))
            var waited: Double?
            let began = ProcessInfo.processInfo.systemUptime
            client.beforeReply = {
                guard !Task.isCancelled, let request = client.requests.last,
                      !visible.contains(Int(request.window.offset)), waited == nil else { return }
                // First speculative request is an upper bound on time to fill.
                #expect(rows.allSatisfy { state.item(at: $0) != nil })
                waited = (ProcessInfo.processInfo.systemUptime - began) * 1000
            }
            state.showRows(rows, now: 1 + elapsed)
            previous.cancel()
            let current = Task { await state.prefetch() }
            if name == "jump" {
                try await wait { state.item(at: rows.upperBound - 1) != nil }
                #expect(client.requests[next].window.offset == 896)
            } else {
                // Nothing else should start until the shared read is released.
                try await Task.sleep(for: .milliseconds(5))
                #expect(client.requests.count == next)
            }
            client.release()
            await current.value
            await previous.value
            try await wait { client.inFlight == 0 }
            client.beforeReply = nil
            // The initial list is not a block read. Reversal may legitimately
            // request its already-evicted first block again.
            let starts = client.requests.dropFirst().map(\.window.offset)
            let repeats = starts.count - Set(starts).count
            #expect(repeats == 0)
            #expect(client.wasCancelled == (name == "jump"))
            #expect(client.peak <= 2)
            #expect(state.scrollAnchor == state.item(at: rows.lowerBound)?.id)
            #expect(state.selectedIDs == [first.id])
            #expect(rows.allSatisfy { state.item(at: $0)?.name == "Item \($0)" })
            let upper = try #require(waited)
            print("FolioPrefetch \(name) visibleUpperMS=\(upper) repeats=\(repeats) requests=\(starts)")
        }
    }

    @Test func reversedLookaheadLeavesRoomForANewLanding() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        client.hold = 384
        state.showRows(290..<310, now: 1)
        let first = Task { await state.prefetch() }
        try await wait { client.held != nil }
        // The viewport is still resident. Keep 384 behind it without
        // filling the second slot with a speculative read of 128.
        state.showRows(260..<280, now: 2)
        let reversed = Task { await state.prefetch() }
        try await Task.sleep(for: .milliseconds(5))
        #expect(client.requests.map(\.window.offset) == [0, 256, 384])
        state.showRows(140..<160, now: 3)
        let landing = Task { await state.prefetch() }
        try await wait { state.item(at: 140) != nil }
        client.release()
        await first.value
        await reversed.value
        await landing.value
        #expect(client.requests.count { $0.window.offset == 128 } == 1)
        #expect(client.peak == 2)
    }

    @Test func fullPageUsesBothSlotsWithoutEvictingVisibleBlocks() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        let limit = DirectoryWindow.selectionLimit
        client.hold = limit
        state.showRows(limit..<(2 * limit))
        let task = Task { await state.prefetch() }
        try await wait { client.held != nil && state.item(at: limit * 2 - 1) != nil }
        #expect(state.item(at: limit) == nil)
        client.release()
        await task.value
        #expect(client.peak == 2)
        #expect(client.requests.count == DirectoryWindow.capacity + 1)
        #expect(state.visibleItems.count == limit)
        #expect(state.directory?.window?.blocks.count == DirectoryWindow.capacity)
        #expect(state.scrollAnchor == state.item(at: limit)?.id)
        #expect(state.item(at: 0) == nil)
    }

    @Test func cancelledReadCannotBeAdoptedEvenBeforeItsOwnerResumes() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        client.hold = 128
        state.showRows(0..<16)
        let previous = Task { await state.prefetch() }
        try await wait { client.held != nil }
        previous.cancel()
        state.showRows(128..<144)
        let current = Task { await state.prefetch() }
        try await wait { state.item(at: 128) != nil }
        client.release()
        await current.value
        await previous.value
        try await wait { client.inFlight == 0 }
        #expect(client.wasCancelled)
        #expect(client.requests.count { $0.window.offset == 128 } == 2)
        #expect(state.errorMessage == nil)
    }

    #if os(macOS)
    @Test func replacingThePaneBetweenPlansCancelsUnclaimedPages() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        client.limit = 32
        client.hold = 128
        state.showRows(0..<16)
        func content(_ browser: BrowserState) -> some View {
            Text("List").modifier(BrowserPrefetchTask(browser: browser))
        }
        let host = NSHostingView(rootView: content(state))
        let frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await wait { client.held != nil }
        state.showRows(128..<144)
        host.rootView = content(BrowserState(client: Client()))
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        client.release()
        try await wait { client.inFlight == 0 }
        #expect(client.wasCancelled)
        #expect(client.requests.map(\.window.offset) == [0, 128])
        #expect(state.item(at: 128) == nil)
        await state.prefetch()
        #expect(client.requests.count { $0.window.offset == 128 } == 2)
        #expect(state.item(at: 128)?.name == "Item 128")
    }
    #endif

    @Test(arguments: [true, false])
    func scrollingDuringCrossPageSelectionKeepsTheLatestAnchor(cancel: Bool) async throws {
        let client = Client()
        client.total = DirectoryWindow.selectionLimit
        let state = BrowserState(client: client)
        await state.loadPending()
        let first = try #require(state.item(at: 0))
        state.showRows(0..<16)
        state.useSelectionTool(.all)
        try #require(state.pendingSelection == .all)
        state.showRows(530..<550)
        if cancel { state.select([first.id]) }
        await state.prefetch()
        if cancel {
            #expect(client.requests[1].window.offset == 512)
            #expect(state.selectedIDs == [first.id])
        } else {
            #expect(state.selectedIDs.count == client.total)
        }
        let top = try #require(state.item(at: 530))
        #expect(state.scrollAnchor == top.id)
    }

    @Test func navigationRetiresTheSameOffsetAndVersion() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        client.hold = 128
        state.showRows(0..<16)
        let previous = Task { await state.prefetch() }
        try await wait { client.held != nil }
        client.path = "/second"
        state.navigate(to: BrowserLocation(client.location))
        await state.loadPending()
        state.showRows(128..<144)
        await state.prefetch()
        client.release()
        await previous.value
        try await wait { client.inFlight == 0 }
        #expect(client.wasCancelled)
        #expect(client.requests.count { $0.window.offset == 128 } == 2)
        #expect(state.item(at: 128)?.resource?.address.local.path == Data("/second/128".utf8))
        #expect(state.errorMessage == nil)
    }

    @Test(arguments: [true, false])
    func promotedShortReadRejectsRevocationOrVersionChange(revoked: Bool) async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        let first = try #require(state.item(at: 0))
        state.select([first.id])
        client.limit = 32
        client.hold = 160
        state.showRows(0..<16)
        let previous = Task { await state.prefetch() }
        try await wait { client.held != nil }
        state.showRows(128..<148)
        previous.cancel()
        #expect(state.item(at: 128) == nil)
        client.version += 1
        if revoked { client.beforeReply = { throw DirectoryFailure(.accessDenied) } }
        client.release()
        await state.prefetch()
        await previous.value
        #expect(!client.wasCancelled)
        #expect(client.requests.map(\.window.offset) == (revoked ? [0, 128, 160] : [0, 128, 160, 192]))
        #expect(state.item(at: 128) == nil)
        if revoked {
            #expect(state.directory == nil)
            #expect(state.selectedIDs.isEmpty)
            #expect(state.errorMessage == LocalAccessMessage.localFiles)
        } else {
            #expect(state.requestID != nil)
            await state.loadPending()
            #expect(state.directory?.window?.version == client.version)
            #expect(state.selectedIDs == [first.id])
            #expect(state.scrollAnchor == state.item(at: 128)?.id)
        }
    }

    @Test func partialEventAndExpiredVersionRequeryVisibleWindow() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        state.showRows(500_000..<500_020)
        await state.prefetch()
        let middle = try #require(state.item(at: 500_000))
        state.select([middle.id])
        await state.observeDirectory()
        #expect(state.requestID != nil)
        await state.loadPending()
        #expect(state.directory?.window?.version == 2)
        #expect(state.selectedIDs == [middle.id])
        #expect(state.scrollAnchor == middle.id)
        client.beforeReply = {
            client.beforeReply = nil
            client.version += 1
            throw DirectoryFailure(.staleResult)
        }
        state.showRows(600_000..<600_020)
        await state.prefetch()
        #expect(state.requestID != nil)
        await state.loadPending()
        #expect(client.requests.suffix(2).first?.window.hasExpectedVersion == false)
        #expect(state.directory?.window?.version == 3)
        #expect(state.item(at: 600_000)?.name == "Item 600000")
        #expect(state.selectedIDs == [middle.id])
        state.showRows(600_000..<600_020)
        await state.prefetch()
        #expect(state.item(at: 500_000) == nil)
        #expect(state.selectedItems.map(\.id) == [middle.id])
        client.beforeReply = { throw DirectoryFailure(.accessDenied) }
        state.showRows(0..<20)
        await state.prefetch()
        #expect(state.directory == nil)
        #expect(state.errorMessage == LocalAccessMessage.localFiles)
    }

    @Test func cancellingPrefetchDoesNotDeliverAnOldWindow() async {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        let (started, signal) = AsyncStream<Void>.makeStream()
        client.beforeReply = {
            signal.finish()
            try await Task.sleep(for: .seconds(20))
        }
        state.showRows(1000..<1020)
        let obsolete = Task { await state.prefetch() }
        for await _ in started {}
        obsolete.cancel()
        await obsolete.value
        #expect(state.item(at: 1000) == nil)
        #expect(state.errorMessage == nil)
        #expect(client.requests.count == 2)
    }

    @Test func reverseAndReloadValidateSelectedIdentityBeforeAccessIsRevoked() async throws {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        let first = try #require(state.item(at: 0))
        #expect(!state.canSortAndGroupLocally && first.name == "Item 0")
        state.select([first.id])
        state.showRows(500_000..<500_030)
        await state.prefetch()
        state.reverseSortOrder()
        await state.loadPending()
        #expect(state.item(at: 499_999)?.name == "Item 500000")
        #expect(state.selectedRows.keys.first == 999_999)
        #expect(state.focusedID == first.id)
        state.retryLoad()
        client.beforeReply = { throw DirectoryFailure(.accessDenied) }
        await state.loadPending()
        #expect(state.directory == nil)
        #expect(state.selectedItems.isEmpty)
        #expect(state.errorMessage == LocalAccessMessage.localFiles)
    }

    @Test func locateOutsideFirstPageAndShortPages() async throws {
        let client = Client()
        client.limit = 31
        let state = BrowserState(client: client)
        await state.loadPending()
        state.updateFilter("needle")
        state.toggleQuickFind()
        await state.loadPending()
        #expect(state.selectedItems.first?.name == "Item 500000")
        #expect(state.item(at: 0) == nil)
        #expect(state.item(at: 500_000)?.id == state.focusedID)
        state.updateFilter("")
        await state.loadPending()
        #expect(state.item(at: 0)?.name == "Item 0")
        state.showRows(500_000..<500_020)
        await state.prefetch()
        client.total = 40
        await state.observeDirectory()
        await state.loadPending()
        #expect(state.directory?.window == nil)
        #expect(state.visibleItems.count == 40)
    }

    @Test func filterOptionsFollowWindowPrefetchAndChangeTheResult() async {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        client.requests = []
        state.updateFilter("*.txt Item*")
        state.filterOptions = BrowserFilterOptions(syntax: .wildcard, caseSensitive: true,
                                                   multipleTerms: true, filterFolders: false)
        await state.loadPending()
        state.showRows(500..<515)
        await state.prefetch()
        #expect(client.requests.count > 1)
        #expect(client.requests.allSatisfy {
            $0.query.syntax == .wildcard && $0.query.multipleTerms && $0.query.skipFolders
            && $0.query.caseSensitive && $0.query.text == "*.txt Item*"
        })
        state.filterOptions.caseSensitive = false
        await state.loadPending()
        #expect(client.requests.last?.query.caseSensitive == false)
        #expect(client.requests.last?.window.offset == 0)
        #expect(client.requests.last?.window.hasExpectedVersion == false)
    }

    @Test func prefetchUsesTheSameVisibilityAsTheFirstPage() async {
        let client = Client()
        let state = BrowserState(client: client)
        await state.loadPending()
        state.showRows(500..<515)
        await state.prefetch()
        #expect(client.requests.count > 1)
        #expect(client.requests.allSatisfy { $0.excludeHidden })
        client.requests = []
        state.toggleHiddenItems()
        await state.loadPending()
        state.showRows(1000..<1020)
        await state.prefetch()
        #expect(client.requests.count > 1)
        #expect(client.requests.allSatisfy { !$0.excludeHidden })
    }
}
