#if os(macOS)
import AppKit
import Foundation
import Observation
import os
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct BreadcrumbBarTests {
    private final class PagedClient: DirectoryEventClient {
        var location: FolioLocation {
            var value = FolioLocation()
            value.source.instanceID = "breadcrumb-instance"
            value.source.sourceID = "local"
            value.address.local.kind = .directory
            value.address.local.path = Data("/breadcrumb-fixture".utf8)
            return value
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            try await firstWindow(query, at: location)
        }

        func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
            var page = FolioDirectoryPage()
            page.directory.id.source = location.source
            page.directory.id.objectID = "directory"
            page.directory.address = location.address
            page.version = 1
            page.total = 512
            page.offset = min(request.window.offset, page.total)
            page.eventCursor.streamID = Data(repeating: 2, count: 16)
            page.eventCursor.sequence = 1
            let start = Int(page.offset)
            let end = min(512, start + Int(request.window.limit))
            page.entries = (start..<end).map { index in
                var entry = FolioDirectoryEntry()
                entry.resource.id.source = location.source
                entry.resource.id.objectID = "\(index)"
                entry.resource.displayName = "Item \(index)"
                entry.resource.address.local.kind = .file
                entry.resource.address.local.path = Data("/breadcrumb-fixture/\(index)".utf8)
                return entry
            }
            return page
        }

        func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                     receive: (DirectoryChange) async throws -> Bool) async throws {}
    }

    @Test func resizingWidthPreservesScrollViewAndMenuHostWithoutRebuilding() throws {
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.cover)
        let host = NSHostingView(rootView: BreadcrumbBar(browser: browser, edit: .constant(nil)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let match = view as? T { return match }
            for subview in view.subviews {
                if let match = findFirst(type, in: subview) { return match }
            }
            return nil
        }

        host.layoutSubtreeIfNeeded()
        let initialScroll = try #require(findFirst(NSScrollView.self, in: host))
        let initialMenuHost = try #require(findFirst(BreadcrumbMenu.Host.self, in: host))

        for width: CGFloat in [640, 520, 260, 800] {
            window.setContentSize(NSSize(width: width, height: 60))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 60)
            host.layoutSubtreeIfNeeded()
            let scroll = try #require(findFirst(NSScrollView.self, in: host))
            let menuHost = try #require(findFirst(BreadcrumbMenu.Host.self, in: host))
            #expect(scroll === initialScroll)
            #expect(menuHost === initialMenuHost)
        }
    }

    @Test func pagedBlockArrivalDoesNotInvalidateBreadcrumbMetadata() async throws {
        let state = BrowserState(client: PagedClient())
        await state.loadPending()
        let changed = OSAllocatedUnfairLock(initialState: Set<String>())
        withObservationTracking {
            _ = state.listing.name
        } onChange: {
            changed.withLock { _ = $0.insert("name") }
        }
        withObservationTracking {
            _ = state.listing.collection
        } onChange: {
            changed.withLock { _ = $0.insert("collection") }
        }

        state.showRows(256..<270, now: 1)
        await state.prefetch()
        #expect(state.item(at: 256)?.name == "Item 256")
        #expect(changed.withLock { $0 }.isEmpty)
    }
}
#endif
