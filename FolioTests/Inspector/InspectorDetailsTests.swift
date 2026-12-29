import Foundation
import Testing
@testable import Folio

struct InspectorDetailsTests {
    @Test func sameNameTracksTheActiveDirectoryWithoutChangingDirection() throws {
        let workspace = WorkspaceState()
        workspace.browser.select(["notes"])
        let left = try #require(InspectorDetails(browser: workspace.browser))
        #expect(left.name == "Notes.md")
        #expect(left.source == "/示例文件")
        #expect(left.size == Int64(2_400).formatted(.byteCount(style: .file)))
        workspace.layout.toggleSplit()
        workspace.browser.navigate(to: SampleDirectorySource.projects)
        #expect(InspectorDetails(browser: workspace.browser) == nil)
        workspace.browser.select(["project-notes"])
        let right = try #require(InspectorDetails(browser: workspace.browser))
        #expect(right.name == left.name)
        #expect(right.size == Int64(1_280).formatted(.byteCount(style: .file)))
        #expect(right.source == "/设计项目")
        #expect(right.modified != left.modified)
        #expect(workspace.layout.direction.sourcePath == right.source)
        #expect(workspace.layout.direction.targetPath == left.source)
        #expect(workspace.layout.targetPane?.browser.selectedIDs == ["notes"])
    }

    @Test func mixedPropertiesAndMissingSizesReplaceIndividualDetails() throws {
        let browser = BrowserState()
        browser.select(["photo-10", "photo-2"])
        let photos = try #require(InspectorDetails(browser: browser))
        #expect(photos.name == "已选 2 项")
        #expect(photos.type == "JPG")
        #expect(photos.size == Int64(5_080_000).formatted(.byteCount(style: .file)))
        #expect(photos.modified == "多个值")

        browser.navigate(to: SampleDirectorySource.projects)
        browser.select(["folder-album", "project-notes"])
        let mixed = try #require(InspectorDetails(browser: browser))
        #expect(mixed.size.contains("另有 1 项大小未知"))
        #expect(mixed.type == "多种类型")
        #expect(mixed.modified == "多个值")
        browser.select(["folder-album"])
        let folder = try #require(InspectorDetails(browser: browser))
        #expect(folder.type == "文件夹")
        #expect(folder.size == "大小未知")
        #expect(folder.modified == "—")
        browser.select([])
        #expect(InspectorDetails(browser: browser) == nil)
    }
}
