import Foundation
import Testing
@testable import Folio

@MainActor
struct DirectoryEventTests {
    private final class Client: DirectoryEventClient {
        var snapshot: FolioDirectoryPage
        var events: [DirectoryChange] = []
        var subscriptions: [UInt64] = []
        var reads = 0
        var probes: [DirectoryPageQuery] = []
        var beforeProbe: (() async throws -> Void)?
        var failure: DirectoryFailure?

        init() {
            var page = FolioDirectoryPage()
            page.directory.id.source.sourceID = "local"
            page.directory.id.source.instanceID = "test"
            page.directory.id.objectID = "root"
            page.directory.address.local.kind = .directory
            page.directory.address.local.path = Data("/root".utf8)
            page.eventCursor.streamID = Data(repeating: 1, count: 16)
            page.eventCursor.sequence = 0
            snapshot = page
        }

        func setRows(_ names: [String], sequence: UInt64) {
            snapshot.entries = names.map { name in
                var entry = FolioDirectoryEntry()
                entry.resource.id.source = snapshot.directory.id.source
                entry.resource.id.objectID = name
                entry.resource.address.local.kind = .file
                entry.resource.address.local.path = Data("/root/\(name)".utf8)
                entry.resource.displayName = name
                return entry
            }
            snapshot.total = Int64(names.count)
            snapshot.eventCursor.sequence = sequence
            snapshot.version = 10 + sequence
        }

        var location: FolioLocation {
            var location = FolioLocation()
            location.source = snapshot.directory.id.source
            location.address = snapshot.directory.address
            return location
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            reads += 1
            return try await LocalDirectorySource.directory(snapshot)
        }

        func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                     receive: (DirectoryChange) async throws -> Bool) async throws {
            subscriptions.append(cursor.sequence)
            if let failure { throw failure }
            for event in events {
                if try await !receive(event) { break }
            }
        }

        func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
            probes.append(request)
            var page = snapshot
            page.offset = request.window.offset
            page.entries = Array(page.entries.dropFirst(Int(page.offset)).prefix(Int(request.window.limit)))
            try await beforeProbe?()
            return page
        }
    }

    @Test func malformedHighlightFailsBeforeMapping() async throws {
        let client = Client()
        client.setRows(["档"], sequence: 1)
        var span = FolioHighlight()
        span.end = 1 // Splits a UTF-8 scalar.
        client.snapshot.entries[0].highlights = [span]
        await #expect(throws: InvalidBrowse.highlight) {
            try await LocalDirectorySource.directory(client.snapshot)
        }
    }

    @Test func repeatedIdentityRejectsThePage() async throws {
        let client = Client()
        client.setRows(["same", "same"], sequence: 1)
        let page = client.snapshot
        do {
            _ = try await LocalDirectorySource.directory(page)
            Issue.record("Duplicate identity accepted")
        } catch let failure as DirectoryFailure {
            #expect(failure.code == .staleResult)
        }
    }

    @Test func cancelledPageWorkReturnsNoSnapshot() async {
        let client = Client()
        client.setRows(["A"], sequence: 1)
        let mapping = Task { [page = client.snapshot] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LocalDirectorySource.directory(page)
        }
        await #expect(throws: CancellationError.self) { try await mapping.value }
    }

    @Test func batchedChangesKeepStableSelectionAndRetireReplacedIdentities() async throws {
        let client = Client()
        client.setRows(["A", "C", "D", "E"], sequence: 0)
        let state = BrowserState(client: client)
        await state.loadPending()
        let anchor = state.visibleItems[1].id
        let replacement = state.visibleItems[2].id
        state.select([anchor, replacement], focus: anchor)
        state.scrollAnchor = anchor
        let subscription = state.subscriptionID
        client.setRows(["A", "B", "C", "D", "E"], sequence: 1)
        client.events = [.contents, .contents]
        await state.observeDirectory()
        #expect(state.visibleItems.map(\.name) == ["A", "B", "C", "D", "E"])
        #expect(client.probes.map(\.window.limit) == [128, 128])
        #expect(client.probes.allSatisfy { !$0.window.hasExpectedVersion })
        #expect(state.directory?.cursor?.sequence == 1)

        // One FSEvents delivery combines a rename, a same-name replacement,
        // an insertion, a deletion and a size change. Event IDs are global.
        client.setRows(["A", "B", "D", "F", "Z"], sequence: 87)
        client.snapshot.entries[2].resource.id.objectID = "D-new"
        client.snapshot.entries[4].resource.id.objectID = "C"
        client.snapshot.entries[4].resource.sizeBytes = 77
        client.events = [.contents]
        await state.observeDirectory()
        #expect(state.visibleItems.map(\.name) == ["A", "B", "D", "F", "Z"])
        #expect(state.visibleItems[2].id != replacement)
        #expect(state.selectedIDs == [anchor])
        #expect(state.focusedID == anchor)
        #expect(state.scrollAnchor == anchor)
        #expect(state.selectedItems.first?.byteCount == 77)
        client.setRows(["A", "B", "D", "F"], sequence: 90)
        client.snapshot.entries[2].resource.id.objectID = "D-new"
        await state.observeDirectory()
        #expect(client.subscriptions == [0, 1, 87])
        #expect(client.reads == 1)
        #expect(state.subscriptionID == subscription)
        #expect(state.requestID == nil)
        #expect(state.directory?.cursor?.sequence == 90)
        #expect(state.selectedIDs.isEmpty)
        #expect(state.scrollAnchor == nil)
        #expect(state.focusedID == nil)
    }

    @Test(arguments: [true, false])
    func droppedEventsOrOlderSnapshotRequireResubscription(explicit: Bool) async {
        let client = Client()
        client.setRows(["A"], sequence: 1)
        let state = BrowserState(client: client)
        await state.loadPending()
        let saved = state.visibleItems[0].id
        state.select([saved])
        state.scrollAnchor = saved
        client.setRows(["A", "B"], sequence: explicit ? 4 : 0)
        client.events = [explicit ? .reload : .contents]
        await state.observeDirectory()
        client.setRows(["A", "B"], sequence: 4)
        #expect(state.requestID != nil)
        #expect(state.subscriptionID == nil)
        #expect(state.directory?.cursor?.sequence == 1)
        await state.loadPending()
        client.events = []
        await state.observeDirectory()
        #expect(client.reads == 2)
        #expect(client.subscriptions == [1, 4])
        #expect(state.visibleItems.map(\.name) == ["A", "B"])
        #expect(state.selectedIDs == [saved])
        #expect(state.scrollAnchor == saved)
        #expect(!state.canGoBack)
    }

    @Test func latePositionResponseCannotReplaceNewLocation() async {
        let client = Client()
        client.setRows(["A"], sequence: 0)
        let state = BrowserState(client: client)
        await state.loadPending()
        client.setRows(["A", "B"], sequence: 1)
        client.events = [.contents]
        client.beforeProbe = {
            client.snapshot.directory.address.local.path = Data("/other".utf8)
            client.setRows(["X"], sequence: 0)
            state.navigate(to: BrowserLocation(client.location))
            await state.loadPending()
        }
        await state.observeDirectory()
        client.beforeProbe = nil
        #expect(state.visibleItems.map(\.name) == ["X"])
        #expect(state.directory?.cursor?.sequence == 0)
        #expect(state.requestID == nil)
    }

    @Test func eventProbesKeepAdvancedConditionsAndZeroWidthMatches() async {
        let client = Client()
        client.setRows([], sequence: 0)
        let state = BrowserState(client: client)
        await state.loadPending()
        state.updateFilter("^ $")
        state.filterOptions = BrowserFilterOptions(syntax: .regex, caseSensitive: true,
                                                   multipleTerms: true, filterFolders: false)
        await state.loadPending()
        client.setRows(["A"], sequence: 1)
        client.snapshot.entries[0].matched = true
        client.snapshot.entries[0].resource.sizeBytes = 100
        client.events = [.contents]
        await state.observeDirectory()
        #expect(client.probes.first?.query.syntax == .regex)
        #expect(client.probes.first?.query.caseSensitive == true)
        #expect(client.probes.first?.query.multipleTerms == true)
        #expect(client.probes.first?.query.skipFolders == true)
        #expect(state.matchCount == 1)
        #expect(state.visibleItems.first?.byteCount == 100)
    }

    @Test func filterUsesDirectoryHighlightsAndRejectsAnOlderSnapshot() async throws {
        let client = Client()
        client.setRows([], sequence: 1)
        let state = BrowserState(client: client)
        await state.loadPending()
        state.reverseSortOrder()
        state.updateFilter("a")
        await state.loadPending()
        client.setRows(["A"], sequence: 2)
        var span = FolioHighlight()
        span.end = 1
        client.snapshot.entries[0].highlights = [span]
        client.events = [.contents]
        await state.observeDirectory()
        let highlighted = try #require(state.visibleItems.first)
        #expect(highlighted.highlights.map { String(highlighted.name[$0]) } == ["A"])
        #expect(client.probes.first?.order == .descending)
        #expect(client.probes.first?.query.text == "a")

        client.setRows([], sequence: 3)
        client.events = [.contents]
        await state.observeDirectory()
        #expect(state.visibleItems.isEmpty)
        #expect(state.directory?.cursor?.sequence == 3)
        #expect(state.requestID == nil)

        client.setRows(["AA", "A"], sequence: 2)
        client.events = [.contents]
        await state.observeDirectory()
        client.setRows(["AA", "A"], sequence: 5)
        #expect(state.directory?.cursor?.sequence == 3)
        #expect(state.requestID != nil)
        await state.loadPending()
        #expect(state.directory?.cursor?.sequence == 5)
        #expect(state.visibleItems.map(\.name) == ["AA", "A"])
    }

    @Test func expiredProbeAndRevokedAccessDoNotCommitCursor() async {
        let client = Client()
        client.setRows(["A"], sequence: 0)
        let state = BrowserState(client: client)
        await state.loadPending()
        client.setRows(["A", "B"], sequence: 1)
        client.events = [.contents]
        client.beforeProbe = { throw DirectoryFailure(.staleResult) }
        await state.observeDirectory()
        #expect(state.requestID != nil)
        #expect(state.directory?.cursor?.sequence == 0)
        await state.loadPending()
        client.failure = DirectoryFailure(.accessDenied)
        await state.observeDirectory()
        #expect(state.visibleItems.isEmpty)
        #expect(state.errorMessage == LocalAccessMessage.localFiles)
        #expect(state.subscriptionID == nil)
        state.retryLoad()
        await state.loadPending()
        #expect(state.visibleItems.count == 2)
    }

    @Test func hiddenAddAndFlagChangesUpdateCountAndSelection() async throws {
        let client = Client()
        client.setRows(["A"], sequence: 0)
        let state = BrowserState(client: client)
        await state.loadPending()
        let id = try #require(state.visibleItems.first?.id)
        state.select([id])
        client.setRows(["A"], sequence: 1)
        client.snapshot.hiddenCount = 1
        client.events = [.contents]
        await state.observeDirectory()
        #expect(client.probes.first?.excludeHidden == true)
        #expect(state.hiddenCount == 1)
        #expect(state.selectedIDs == [id])
        client.setRows([], sequence: 2)
        client.snapshot.hiddenCount = 2
        client.events = [.contents]
        await state.observeDirectory()
        #expect(state.requestID == nil)
        #expect(client.reads == 1)
        #expect(state.hiddenCount == 2)
        #expect(state.visibleItems.isEmpty)
        #expect(state.selectedIDs.isEmpty)
    }
}
