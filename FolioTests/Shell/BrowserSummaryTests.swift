import Foundation
import Testing
@testable import Folio

struct BrowserSummaryTests {
    @Test func countsKnownAndUnknownSizesSeparately() {
        let browser = BrowserState(items: [
            BrowserItem(id: "empty", name: "Empty", kind: .file, byteCount: 0),
            BrowserItem(id: "folder", name: "Album", kind: .directory),
            BrowserItem(id: "notes", name: "Notes", kind: .file, byteCount: 450)
        ])
        let all = BrowserSummary(browser: browser)
        #expect(all.visibleCount == 3)
        #expect(all.selectedCount == 0)
        #expect(all.knownBytes == 450)
        #expect(all.unknownCount == 1)
        browser.select(["empty", "folder"])
        let mixed = BrowserSummary(browser: browser)
        #expect(mixed.selectedCount == 2)
        #expect(mixed.knownBytes == 0)
        #expect(mixed.unknownCount == 1)
        browser.select(["folder"])
        let folder = BrowserSummary(browser: browser)
        #expect(folder.knownBytes == nil)
        #expect(folder.sizeDescription.contains("大小未知"))
    }

    @Test func switchingDirectionRestoresTheSourcesOwnTotals() {
        let workspace = WorkspaceState()
        workspace.browser.select(["notes", "report"])
        workspace.layout.toggleSplit()
        workspace.browser.select(["photo-2"])
        let right = BrowserSummary(browser: workspace.browser)
        #expect(right.selectedCount == 1)
        #expect(right.knownBytes == 1_260_000)
        workspace.layout.swapDirection()
        let left = BrowserSummary(browser: workspace.browser)
        #expect(left.selectedCount == 2)
        #expect(left.knownBytes == 87_000)
    }

    @Test func statusCountsFollowResultsAndKeepCollapsedGroups() {
        let list = BrowserState(items: [
            BrowserItem(id: "a", name: "A.txt", kind: .file),
            BrowserItem(id: "b", name: "B.jpg", kind: .file),
            BrowserItem(id: "c", name: ".C.txt", kind: .file)
        ])
        func text() -> String { BrowserStatusSummary(list: list, address: nil, usage: nil).detail }
        #expect(text() == "共 2 项")
        list.toggleHiddenItems()
        #expect(text() == "共 3 项")
        list.updateFilter("txt")
        list.setSingleGroup(.extension(caseSensitive: false))
        list.select(["a", "c"])
        list.collapseAllGroups()
        #expect(!list.collapsedGroupPaths.isEmpty)
        #expect(text() == "共 2 项 · 已选 2 项目")
        list.select([])
        #expect(text() == "共 2 项")
        list.updateFilter("missing")
        #expect(text() == "共 0 项")
    }

    @Test func statusOnlyShowsCapacityForCurrentLocation() async throws {
        let list = BrowserState(items: [])
        var address = FolioAddress()
        address.local.path = LocalFiles.path(of: FileManager.default.temporaryDirectory)
        address.local.kind = .directory
        let usage = try #require(VolumeUsage(address: address, total: 512_000_000_000, available: 384_000_000_000))
        #expect(usage.used == 128_000_000_000)
        #expect(usage.total == 512_000_000_000)
        let used = Int64(usage.used).formatted(.byteCount(style: .file))
        let total = Int64(usage.total).formatted(.byteCount(style: .file))
        func text(_ location: FolioAddress?) -> String {
            BrowserStatusSummary(list: list, address: location, usage: usage).detail
        }
        #expect(text(address) == "共 0 项 · \(used) / \(total)")
        #expect(text(nil) == "共 0 项")
        #expect(text(BrowserLocation.recentFiles(source: .init()).fileLocation?.address) == "共 0 项")
        #expect(text(BrowserLocation.collection("id", source: .init()).fileLocation?.address) == "共 0 项")
        #expect(VolumeUsage(address: address, total: 1, available: 2) == nil)
        let actual = await VolumeUsage.read(at: address)
        #expect(actual != nil)
        address.local.path = LocalFiles.path(of: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        #expect(text(address) == "共 0 项")
        let missing = await VolumeUsage.read(at: address)
        #expect(missing == nil)
        let connection = NetworkConnection(profile: UUID(), name: UUID().uuidString, kind: .sftp, host: "dev")
        let offline = URL(filePath: connection.mountPath, directoryHint: .isDirectory)
        NetworkVolumes.register(.init(connection: connection, volume: .init(path: offline.path, identity: "offline")))
        address.local.path = LocalFiles.path(of: offline)
        let disconnected = await VolumeUsage.read(at: address)
        #expect(disconnected == nil)
    }
}
