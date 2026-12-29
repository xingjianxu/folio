import Foundation
import Testing
@testable import Folio

struct PaneResizeTests {
    @Test func repeatedMaximizationPreservesNestedDimensionsAndSwappedPanes() throws {
        let layout = PaneLayout()
        let a = layout.activePane
        let b = try #require(layout.split(a, along: .horizontal))
        let c = try #require(layout.split(b, along: .vertical))
        let tab = c.addTab()
        tab.browser.navigate(to: SampleDirectorySource.cover)
        guard case let .split(outer, _, .split(inner, _, _)) = layout.root else {
            Issue.record("missing nested split")
            return
        }
        layout.resize(outer.id, to: 0.4, available: 800)
        layout.resize(inner.id, to: 0.65, available: 500)
        layout.setSizeLock(.first, on: inner.id, available: 500)
        layout.activate(a)
        layout.swapPositions()
        for _ in 0..<10 {
            layout.toggleMaximized()
            #expect(layout.isMaximized)
            layout.resize(to: 0.3, available: 800)
            layout.equalize(outer.id)
            layout.setSizeLock(nil, on: inner.id, available: 500)
            layout.toggleMaximized()
            #expect(!layout.isMaximized)
            #expect(layout.panes.map(\.id) == [c.id, b.id, a.id])
            #expect(layout.activePane === a)
            #expect(layout.targetPane === c)
            #expect(layout.left.selectedTab === tab)
            #expect(layout.left.browser.currentLocation == SampleDirectorySource.cover)
            guard case let .split(root, _, .split(child, _, _)) = layout.root else {
                Issue.record("lost nested split")
                return
            }
            #expect(root.id == outer.id && child.id == inner.id)
            #expect(root.ratio == 0.4 && child.ratio == 0.65)
            #expect(child.sizeLock?.length == 325)
        }
        layout.swapPositions()
        #expect(layout.panes.map(\.id) == [a.id, b.id, c.id])
        layout.swapDirection()
        #expect(layout.activePane === c)
        #expect(layout.panes.map(\.id) == [a.id, b.id, c.id])
    }

    @Test(arguments: [PaneAxis.horizontal, .vertical])
    func lockedSideKeepsItsLengthUntilUnlocked(axis: PaneAxis) throws {
        let layout = PaneLayout()
        _ = try #require(layout.split(layout.activePane, along: axis))
        guard case let .split(divider, _, _) = layout.root else {
            Issue.record("missing divider")
            return
        }
        layout.resize(to: 0.4, available: 600)
        layout.setSizeLock(.second, on: divider.id, available: 600)
        layout.resize(to: 0.6, available: 600)
        layout.equalize(divider.id)
        #expect(layout.splitRatio == 0.4)
        #expect(layout.leftWidth(available: 800, ratio: 0.4) == 440)
        let minimum: CGFloat = axis == .horizontal ? 170 : 120
        #expect(layout.leftWidth(available: 400, ratio: 0.4) == minimum)
        #expect(layout.leftWidth(available: 800, ratio: 0.4) == 440)
        layout.setSizeLock(nil, on: divider.id, available: 800)
        #expect(layout.splitRatio == 0.55)
        layout.equalize(divider.id)
        #expect(layout.splitRatio == 0.5)
        layout.setSizeLock(.first, on: divider.id, available: 600)
        #expect(layout.leftWidth(available: 800, ratio: 0.5) == 300)
        layout.setSizeLock(nil, on: UUID(), available: 600)
        layout.setSizeLock(nil, on: divider.id, available: .nan)
        #expect(layout.leftWidth(available: 800, ratio: 0.5) == 300)
        for available: CGFloat in [0, 1, 3, 120, 239, 300, 339, 340, 1024] {
            let length = layout.leftWidth(available: available, ratio: 0.5)
            #expect(length.isFinite && length >= 0 && available - length >= 0)
        }
    }

    @Test func maximizeIsTemporaryButSizeLockSurvivesSceneRestore() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        layout.toggleMaximized()
        #expect(!layout.isMaximized)
        layout.toggleSplit()
        guard case let .split(divider, _, _) = layout.root else {
            Issue.record("missing divider")
            return
        }
        layout.setSizeLock(.first, on: divider.id, available: 600)
        layout.toggleMaximized()
        let snapshot = SavedWindow(workspace, spaceID: UUID())
        let bytes = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(SavedWindow.self, from: bytes).restore().selectedTab.layout
        #expect(!restored.isMaximized)
        #expect(restored.panes.map(\.id) == layout.panes.map(\.id))
        #expect(restored.leftWidth(available: 800, ratio: 0.5) == 300)
        layout.split(layout.activePane, along: .vertical)
        #expect(!layout.isMaximized)
        layout.toggleMaximized()
        layout.close(layout.activePane)
        #expect(!layout.isMaximized)
        layout.toggleMaximized()
        layout.toggleSplit()
        #expect(!layout.isMaximized && !layout.isSplit)
    }
}
