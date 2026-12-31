import Foundation
import Testing
@testable import Folio

@MainActor
struct FloatingToolTests {
    @Test func floatingKeepsThePreviewInstanceItsDividerAndItsOwner() throws {
        let layout = PaneLayout()
        let source = layout.activePane
        source.browser.select(["notes"])
        let tool = layout.openTool(.preview(nil))
        tool.setFollow(.independent, in: layout, jobs: [])
        let content = ToolPane.Content.preview(.sample(SampleDirectorySource.root, "notes"))
        let inspector = layout.openTool(.inspector(nil))
        guard case let .split(_, _, .split(inner, _, _)) = layout.root else {
            Issue.record("缺少预览分隔线")
            return
        }
        layout.resize(inner.id, to: 0.6, available: 500)
        layout.setSizeLock(.first, on: inner.id, available: 500)
        layout.setFloating(true, for: tool)
        #expect(layout.floatingTools.first === tool)
        #expect(layout.dockedRoot.leaves.map(\.id) == [source.id, inspector.id])
        #expect(layout.dockedRoot.minimumSize.height == 120)
        #expect(layout.targetPane == nil)
        let other = PaneLayout()
        other.setFloating(false, for: tool)
        #expect(tool.isFloating)
        source.browser.select(["report"])
        #expect(tool.displayed(in: layout, jobs: []) == content)
        let tab = source.addTab()
        #expect(!layout.dock(tab.id, from: source, at: .bottom, of: tool.id))
        #expect(source.selectedTab === tab)
        layout.toggleMaximized()
        layout.setFloating(false, for: tool)
        #expect(!layout.isMaximized)
        #expect(layout.floatingTools.isEmpty)
        guard case let .split(_, _, .split(restored, .leaf(.tool(preview)), _)) = layout.dockedRoot else {
            Issue.record("未恢复预览分隔线")
            return
        }
        #expect(preview === tool)
        #expect(restored.id == inner.id)
        #expect(restored.sizeLock?.length == 300)
        #expect(preview.displayed(in: layout, jobs: []) == content)
    }

    @Test func closingTheOriginalSiblingOrCollapsingLeavesEveryFloatingToolReachable() throws {
        let layout = PaneLayout()
        let first = layout.activePane
        let second = try #require(layout.split(first, along: .horizontal))
        let preview = layout.openTool(.preview(nil))
        let jobs = layout.openTool(.jobs(nil))
        layout.setFloating(true, for: preview)
        layout.setFloating(true, for: jobs)
        #expect(layout.isSplit && !layout.hasTools)
        #expect(layout.right === second)
        layout.close(second)
        #expect(!layout.isSplit)
        #expect(layout.activePane === first)
        #expect(layout.floatingTools.map(\.id) == [preview.id, jobs.id])
        layout.setFloating(false, for: jobs)
        #expect(layout.dockedRoot.leaves.map(\.id) == [first.id, jobs.id])
        layout.toggleSplit()
        #expect(!layout.isSplit)
        #expect(layout.floatingTools.first === preview)
        layout.setFloating(false, for: preview)
        #expect(layout.dockedRoot.leaves.map(\.id) == [first.id, preview.id])
        layout.setFloating(true, for: preview)
        layout.closeTool(preview)
        #expect(layout.floatingTools.isEmpty)
        #expect(layout.root.leaves.map(\.id) == [first.id])
    }

    @Test func resizingVisibleBranchesDoesNotCountFloatingMinimumsOrOverwriteTheirDivider() throws {
        let layout = PaneLayout()
        let first = layout.activePane
        let second = try #require(layout.split(first, along: .horizontal))
        let tool = layout.openTool(.inspector(nil))
        layout.setFloating(true, for: tool)
        layout.resize(to: 0.7, available: 600)
        #expect(layout.splitRatio == 0.7)
        #expect(layout.leftWidth(available: 600, ratio: 0.7) == 420)
        layout.close(first)
        #expect(layout.activePane === second)
        layout.toggleSplit()
        layout.resize(to: 0.6, available: 1000)
        #expect(layout.splitRatio == 0.6)
        layout.setFloating(false, for: tool)
        #expect(layout.splitRatio == 0.5)
        #expect(layout.root.leaves.count == 3)
    }

    #if os(macOS)
    @Test func initialPlacementUsesTheUnoccupiedSideOfTheDisplay() {
        let screen = CGRect(x: 0, y: 50, width: 1440, height: 810)
        let left = CGRect(x: 0, y: 380, width: 720, height: 480)
        let right = left.offsetBy(dx: left.width, dy: 0)
        for owner in [left, right] {
            let frame = FloatingToolHost.initialFrame(beside: owner, screen: screen, index: 0)
            #expect(screen.contains(frame))
            #expect(!owner.intersects(frame))
        }
    }

    @Test func screenRemovalRecoversTheTitleBarAndBoundsOnTheOwnerScreen() {
        let main = CGRect(x: 0, y: 50, width: 1440, height: 810)
        let left = CGRect(x: -1720, y: -50, width: 1720, height: 970)
        let panel = CGRect(x: -520, y: 230, width: 480, height: 300)
        #expect(FloatingToolHost.visibleFrame(panel, screens: [main, left], fallback: main) == panel)
        let recovered = FloatingToolHost.visibleFrame(panel, screens: [main], fallback: main)
        #expect(recovered == CGRect(x: 0, y: 230, width: 480, height: 300))
        let partial = CGRect(x: -80, y: 700, width: 480, height: 300)
        #expect(FloatingToolHost.visibleFrame(partial, screens: [left, main], fallback: left)
                == CGRect(x: 0, y: 560, width: 480, height: 300))
        let oversized = CGRect(x: -2000, y: 0, width: 1800, height: 1000)
        #expect(FloatingToolHost.visibleFrame(oversized, screens: [], fallback: main) == main)
    }
    #endif
}
