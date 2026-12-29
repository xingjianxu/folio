import Foundation
import Testing
@testable import Folio

@MainActor
struct PaneTreeTests {
    private typealias Sample = SampleDirectorySource

    @Test func nestedSceneRestoresLocationsRatiosIdentityAndFocusAcrossSpacesAndRelaunch() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WindowSessionStore(url: url)
        let id = UUID()
        let session = store.open(id, multiple: false) { _ in }
        let original = session.space
        let layout = session.workspace.selectedTab.layout
        let left = layout.activePane
        left.browser.navigate(to: Sample.cover)
        let top = try #require(layout.split(left, along: .horizontal))
        top.browser.navigate(to: Sample.album)
        top.addTab().browser.navigate(to: Sample.pages)
        top.browser.reverseSortOrder()
        let bottom = try #require(layout.split(top, along: .vertical))
        bottom.browser.navigate(to: Sample.projects)
        layout.activate(top)
        layout.resize(to: 0.4, available: 800)
        guard case let .split(_, _, .split(inner, _, _)) = layout.root else {
            Issue.record("missing nested split")
            return
        }
        layout.resize(inner.id, to: 0.65, available: 500)
        let another = SpaceConfiguration(name: "独立")
        try store.addSpace(another)
        try store.activate(another.id, in: session)
        #expect(!session.workspace.selectedTab.layout.isSplit)
        store.terminate()

        let next = try WindowSessionStore(url: url)
        let window = next.open(id, multiple: false) { _ in }
        try next.activate(original.id, in: window)
        let restored = window.workspace.selectedTab.layout
        guard case let .split(outer, .leaf(.browser(a)),
                              .split(nested, .leaf(.browser(b)), .leaf(.browser(c)))) = restored.root else {
            Issue.record("lost nested layout")
            return
        }
        #expect(outer.axis == .horizontal)
        #expect(outer.ratio == 0.4)
        #expect(nested.axis == .vertical)
        #expect(nested.ratio == 0.65)
        #expect(restored.panes.map(\.id) == [left.id, top.id, bottom.id])
        #expect(restored.activePane === b)
        #expect(restored.targetPane === c)
        #expect(b.tabs.count == 2)
        #expect(b.tabs.first?.browser.currentLocation == Sample.album)
        #expect(b.browser.currentLocation == Sample.pages)
        #expect(!b.browser.isAscending)
        b.browser.navigate(to: Sample.empty)
        #expect(a.browser.currentLocation == Sample.cover)
        #expect(c.browser.currentLocation == Sample.projects)
        #expect(a.browser.isAscending && c.browser.isAscending)
        restored.close(b)
        #expect(restored.activePane === c)
        #expect(restored.targetPane === a)
        #expect(restored.splitRatio == 0.4)
        #expect(restored.panes.map(\.id) == [a.id, c.id])
        next.terminate()
        let last = try WindowSessionStore(url: url)
        let reopened = last.open(id, multiple: false) { _ in }.workspace.selectedTab.layout
        #expect(reopened.panes.map(\.id) == [a.id, c.id])
        #expect(reopened.activePane.id == c.id)
    }

    @Test func closingInactiveAndStaleLeavesPreservesTheEntireSurvivingBranch() throws {
        let layout = PaneLayout()
        let first = layout.activePane
        let last = try #require(layout.split(first, along: .vertical))
        let middle = try #require(layout.split(first, along: .horizontal))
        layout.resize(to: 0.35, available: 500)
        layout.activate(last)
        layout.close(middle)
        #expect(layout.activePane === last)
        #expect(layout.targetPane === first)
        #expect(layout.splitRatio == 0.35)
        #expect(layout.split(middle, along: .vertical) == nil)
        layout.close(middle)
        layout.activate(middle)
        #expect(layout.activePane === last)
        let bottom = try #require(layout.split(last, along: .horizontal))
        layout.close(first)
        #expect(layout.panes.map(\.id) == [last.id, bottom.id])
        #expect(layout.activePane === bottom)
        #expect(layout.targetPane === last)
        #expect(layout.splitRatio == 0.5)
        layout.close(bottom)
        layout.close(last)
        #expect(layout.activePane === last)
        #expect(layout.targetPane == nil)
        #expect(!layout.isSplit)
    }

    @Test func pointerCanOpenDirectoryInThirdPaneAndIgnoresClosedBrowsers() throws {
        let layout = PaneLayout()
        let first = layout.activePane
        layout.toggleSplit()
        let bottom = try #require(layout.split(layout.activePane, along: .vertical))
        bottom.browser.navigate(to: Sample.album)
        let original = bottom.browser
        let item = try #require(original.visibleItems.first { $0.name == "封面" })
        layout.activate(first)
        #expect(layout.openDirectoryTab(item: item, in: original))
        #expect(layout.activePane === bottom)
        #expect(layout.targetPane === first)
        #expect(bottom.browser.currentLocation == Sample.cover)
        #expect(bottom.tabs.count == 2)
        #expect(first.tabs.count == 1)
        layout.toggleSplit()
        #expect(layout.activePane === bottom)
        #expect(layout.pane(showing: first.browser) == nil)
        #expect(layout.targetPane == nil)
    }

    @Test func staleFocusAndInvalidRatiosNeverDetachTheActivePane() throws {
        let layout = PaneLayout()
        let a = layout.activePane
        let b = try #require(layout.split(a, along: .vertical))
        let stale = UUID()
        layout.restore(layout.root, active: stale, target: a.id)
        #expect(layout.activePane === a)
        #expect(layout.targetPane === b)
        layout.resize(stale, to: 0.7, available: 500)
        layout.resize(to: .nan, available: 500)
        layout.resize(to: 0.7, available: 0)
        #expect(layout.splitRatio == 0.5)
        let divider = try JSONDecoder().decode(PaneDivider.self, from: Data(#"{"axis":"vertical","ratio":2}"#.utf8))
        #expect(divider.ratio == 0.5)
        #expect(layout.root.minimumSize.height == 241)
    }

    @Test func splitStoresActiveRightAndRejectsDuplicateIDs() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID()
        let store = try WindowSessionStore(url: url)
        let layout = store.open(id, multiple: false) { _ in }.workspace.selectedTab.layout
        let right = try #require(layout.split(layout.activePane, along: .horizontal))
        right.selectedTab.isPinned = true
        layout.activate(right)
        layout.resize(to: 0.6, available: 800)
        store.terminate()
        let bytes = try Data(contentsOf: url)
        let document = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(document["version"] as? Int == 3)
        let next = try WindowSessionStore(url: url)
        let restored = next.open(id, multiple: false) { _ in }.workspace.selectedTab.layout
        #expect(restored.panes.map(\.id) == layout.panes.map(\.id))
        #expect(restored.activePane.id == layout.activePane.id)
        #expect(restored.activePane === restored.right)
        #expect(restored.activePane.selectedTab.isPinned)
        #expect(restored.splitRatio == 0.6)
        let invalid = String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: layout.activePane.id.uuidString, with: layout.left.id.uuidString)
        try Data(invalid.utf8).write(to: url)
        #expect(throws: DecodingError.self) { try WindowSessionStore(url: url) }
        #expect(try Data(contentsOf: url) == Data(invalid.utf8))
    }
}
