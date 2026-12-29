import Testing
@testable import Folio

struct PaneSourceTargetTests {
    @Test func directionUsesCurrentTabsAndSwapsWithoutMovingPanes() throws {
        let layout = PaneLayout()
        let left = layout.left
        #expect(left.browser.navigate(to: SampleDirectorySource.cover))
        layout.toggleSplit()
        let right = try #require(layout.right)
        #expect(layout.targetPane === left)
        #expect(layout.direction.sourcePath == "/示例文件")
        #expect(layout.direction.targetPath == "/设计项目/画册/封面")
        #expect(layout.direction.isTargetReadOnly)
        #expect(!layout.direction.canPreviewCopy)

        layout.activate(left)
        #expect(layout.targetPane === right)
        #expect(layout.direction.sourcePath == "/设计项目/画册/封面")
        #expect(layout.direction.targetPath == "/示例文件")
        #expect(layout.direction.canPreviewCopy)
        layout.swapDirection()
        #expect(layout.activePane === right)
        #expect(layout.left === left)
        #expect(layout.direction.isTargetReadOnly)

        let coverTab = left.selectedTab
        #expect(left.addTab().browser.navigate(to: SampleDirectorySource.pages))
        #expect(layout.direction.targetPath == "/设计项目/画册/内页")
        #expect(layout.direction.canPreviewCopy)
        left.selectTab(coverTab.id)
        #expect(layout.direction.isTargetReadOnly)
    }

    @Test func singlePaneNeverReusesClosedTarget() throws {
        let layout = PaneLayout()
        #expect(layout.targetPane == nil)
        let closed = layout.left
        #expect(closed.browser.navigate(to: SampleDirectorySource.pages))
        layout.toggleSplit()
        let retained = try #require(layout.right)
        #expect(layout.direction.canPreviewCopy)
        layout.toggleSplit()
        layout.swapDirection()
        layout.activate(closed)
        #expect(layout.activePane === retained)
        #expect(layout.targetPane == nil)
        #expect(layout.direction.targetPath == nil)
        #expect(!layout.direction.canPreviewCopy)
        layout.toggleSplit()
        #expect(layout.targetPane === retained)
        #expect(layout.direction.targetPath == "/示例文件")
        #expect(!layout.direction.canPreviewCopy)
    }

    @Test func failedNavigationDoesNotOfferCopyToPreviousLocation() {
        let layout = PaneLayout()
        #expect(layout.left.browser.navigate(to: SampleDirectorySource.empty))
        layout.toggleSplit()
        #expect(layout.direction.canPreviewCopy)
        #expect(!layout.left.browser.navigate(to: SampleDirectorySource.unreadable))
        #expect(!layout.direction.canPreviewCopy)
        layout.swapDirection()
        #expect(!layout.direction.canPreviewCopy)
    }
}
