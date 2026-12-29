import Foundation
import Testing
@testable import Folio

@MainActor
struct PaneTargetLockTests {
    private typealias Sample = SampleDirectorySource

    @Test func lockAndAutomaticTargetFollowSeparateBrowserHistory() throws {
        let layout = PaneLayout()
        let a = layout.activePane
        a.browser.navigate(to: Sample.album)
        let b = try #require(layout.split(a, along: .horizontal))
        b.browser.navigate(to: Sample.pages)
        let c = try #require(layout.split(b, along: .vertical))
        #expect(layout.targetPane === b)
        layout.activate(a)
        #expect(layout.targetPane === c)
        layout.lockTarget(b)
        #expect(layout.targetPane === b)
        let tool = layout.openTool(.inspector(nil))
        layout.activate(c)
        layout.closeTool(tool)
        #expect(layout.targetPane === b)
        #expect(layout.direction.canPreviewCopy)
        #expect(TransferKind.copy.actionTitle(in: layout) == "复制到目标  /设计项目/画册/内页")
        #expect(BrowserCommand.transfer(.move).result(in: layout).title == "移动到目标  /设计项目/画册/内页")
        layout.swapPositions()
        #expect(layout.targetPane === b)
        layout.unlockTarget()
        #expect(layout.targetPane === a)
        layout.lockTarget(b)
        layout.swapDirection()
        #expect(layout.activePane === b)
        #expect(layout.lockedTargetID == c.id)
        layout.activate(a)
        #expect(layout.targetPane === c)
        layout.unlockTarget()
        #expect(layout.targetPane === b)
    }

    @Test func sameSourceReadOnlyAndFailedTargetDoNotFallBackToAnotherPane() throws {
        let layout = PaneLayout()
        let a = layout.activePane
        a.browser.navigate(to: Sample.album)
        let b = try #require(layout.split(a, along: .horizontal))
        b.browser.navigate(to: Sample.pages)
        layout.lockTarget(a)
        let c = try #require(layout.split(b, along: .vertical))
        let context = CommandContext(layout: layout, presentation: CommandPresentation())
        BrowserCommand.switchPane.perform(in: context)
        #expect(layout.activePane === a)
        #expect(layout.lockedTargetID == a.id)
        #expect(layout.targetPane == nil)
        #expect(layout.lockedTargetProblem?.contains("成为源") == true)
        layout.activate(c)
        let tab = a.addTab()
        #expect(layout.lockedTargetProblem?.contains("不同") == true)
        #expect(!layout.direction.canPreviewCopy)
        tab.browser.navigate(to: Sample.cover)
        #expect(layout.lockedTargetProblem?.contains("只读") == true)
        #expect(!layout.direction.canPreviewCopy)
        #expect(layout.targetPane === a)
        #expect(!tab.browser.navigate(to: Sample.unreadable))
        #expect(layout.lockedTargetProblem?.contains("不可用") == true)
        layout.lockTarget(b)
        #expect(layout.targetPane === b)
        #expect(layout.lockedTargetProblem == nil)
        layout.lockTarget(a)
        layout.lockTarget(c)
        #expect(layout.targetPane === b)
    }

    @Test func savedLockRestoresByIDAndClosedLockNeverBecomesAnImplicitPicker() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        let a = layout.activePane
        a.browser.navigate(to: Sample.album)
        let b = try #require(layout.split(a, along: .horizontal))
        b.browser.navigate(to: Sample.pages)
        layout.lockTarget(a)
        let c = try #require(layout.split(b, along: .vertical))

        func roundTrip() throws -> PaneLayout {
            let bytes = try JSONEncoder().encode(SavedWindow(workspace, spaceID: UUID()))
            return try JSONDecoder().decode(SavedWindow.self, from: bytes).restore().selectedTab.layout
        }
        let restored = try roundTrip()
        #expect(restored.targetPane?.id == a.id)
        #expect(restored.activePane.id == c.id)
        restored.unlockTarget()
        #expect(restored.targetPane?.id == b.id)

        layout.close(a)
        layout.activate(b)
        layout.lockTarget(a)
        #expect(layout.targetPane == nil)
        let closed = try roundTrip()
        #expect(closed.lockedTargetProblem?.contains("已关闭") == true)
        #expect(closed.targetPane == nil)
        let stale = CommandContext(layout: closed, presentation: CommandPresentation())
        for kind in [TransferKind.copy, .move] {
            #expect(PaneTransfer.problem(kind, source: stale.browser, target: nil,
                                         layout: closed) == closed.lockedTargetProblem)
            #expect(!BrowserCommand.transfer(kind).isAvailable(in: stale))
        }
        closed.unlockTarget()
        #expect(!stale.acceptsCommands)
        #expect(closed.targetPane?.id == c.id)

        layout.toggleSplit()
        #expect(layout.lockedTargetProblem != nil)
        layout.unlockTarget()
        #expect(layout.targetPane == nil)
        #expect(layout.lockedTargetProblem == nil)
    }
}
