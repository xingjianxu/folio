import Foundation
import Testing
@testable import Folio

@MainActor
struct DirectorySizesTests {
    private final class Client: DirectorySizeClient {
        var requests: [DirectorySizeQuery] = []
        var beforeReply: (() async -> Void)?
        var items: [BrowserItem] = []
        var window: DirectoryWindow?

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            BrowserDirectory(location: query.location ?? BrowserLocation(id: "fixture"), name: "Fixture",
                             items: items, window: window)
        }

        func measureDirectory(_ request: DirectorySizeQuery) async throws -> FolioDirectorySize? {
            requests.append(request)
            await beforeReply?()
            let path = String(decoding: request.location.address.local.path, as: UTF8.self)
            switch path {
            case "/manual" where !request.refresh: return nil
            case "/denied": throw DirectoryFailure(.accessDenied)
            case "/empty": return FolioDirectorySize()
            default:
                var size = FolioDirectorySize()
                size.logicalBytes = request.refresh ? 120 : 40
                size.allocatedBytes = 4096
                size.fileCount = 2
                size.directoryCount = 3
                return size
            }
        }
    }

    private func folder(_ name: String) -> BrowserItem {
        var resource = FolioResource()
        resource.id.source.instanceID = "fixture"
        resource.id.source.sourceID = "local"
        resource.id.objectID = name
        resource.address.local.path = Data("/\(name)".utf8)
        resource.address.local.kind = .directory
        return BrowserItem(id: name, name: name, kind: .directory, resource: resource)
    }

    @Test func fileSizeOrderIgnoresCachedDirectoryMeasurements() async throws {
        let client = Client()
        client.items = ["denied", "empty", "folder", "manual", "tied"].map(folder)
        client.items.append(BrowserItem(id: "file", name: "file", kind: .file, byteCount: 90))
        client.items.append(BrowserItem(id: "zero", name: "zero", kind: .file, byteCount: 0))
        let browser = BrowserState(client: client)
        await browser.loadPending()
        #expect(client.requests.isEmpty)
        let sizes = browser.directorySizes
        for item in client.items {
            if let location = item.destination {
                await sizes.measure(location, using: client, policy: .default)?.value
            }
        }
        let statuses = client.items.compactMap(\.destination).map { sizes[$0] }
        #expect(statuses[0].label == "不可读")
        #expect(statuses[0].bytes == nil)
        #expect(statuses[1].label == "空目录")
        #expect(statuses[1].bytes == 0)
        #expect(statuses[2].details[1].contains("实际占用"))
        #expect(statuses[2].details[2] == "2 个文件，3 个子目录")
        #expect(statuses[3].label == "未计算")
        var zero = FolioDirectorySize()
        zero.fileCount = 1
        #expect(DirectorySizeStatus.measured(zero).label == "0 字节")

        let all = BrowserSummary(browser: browser)
        #expect(all.knownBytes == 170)
        #expect(all.unknownCount == 2)
        browser.select(["empty", "denied"])
        let mixed = BrowserSummary(browser: browser)
        #expect(mixed.knownBytes == 0)
        #expect(mixed.unknownCount == 1)
        #expect(mixed.sizeDescription.contains("另有 1 项大小未知"))
        browser.select(["folder"])
        #expect(BrowserSummary(browser: browser).knownBytes == 40)
        #expect(InspectorDetails(browser: browser)?.size == statuses[2].label)
        browser.setDirectoryPlacement(.mixed)
        browser.sortByColumn(.size, defaultDirection: .desc)
        #expect(browser.sortSpec.primaryKey?.direction == .desc)
        #expect(browser.visibleItems.map(\.id) == ["file", "zero", "denied", "empty", "folder", "manual", "tied"])
        #expect(browser.item(at: 4)?.id == "folder")
        browser.sortByColumn(.size, defaultDirection: .desc)
        #expect(browser.sortSpec.primaryKey?.direction == .asc)
        #expect(browser.visibleItems.map(\.id) == ["zero", "file", "denied", "empty", "folder", "manual", "tied"])
        #expect(browser.selectedItems.map(\.id) == ["folder"])
        browser.sortByColumn(.name())
        #expect(browser.sortSpec.keys.map(\.key) == [.name(), .size])
        browser.reverseSortOrder()
        #expect(!browser.isAscending)
        #expect(browser.visibleItems.map(\.id) == ["zero", "tied", "manual", "folder", "file", "empty", "denied"])
        #expect(client.requests.count == 5)
    }

    @Test func reloadingClearsOldSizesAndPreservesAbsoluteRowsForPagedDirectories() async throws {
        let client = Client()
        let empty = folder("empty")
        let location = try #require(empty.destination)
        client.items = [empty, BrowserItem(id: "file", name: "file", kind: .file, byteCount: 90)]
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let sizes = browser.directorySizes
        browser.setDirectoryPlacement(.foldersLast)
        browser.sortByColumn(.size, defaultDirection: .desc)
        await sizes.measure(location, using: client, policy: .default)?.value
        #expect(browser.item(at: 0)?.id == "file")

        let query = DirectoryQuery(location: location, ascending: true, text: "", locate: false)
        var window = DirectoryWindow(version: 7, total: 500, query: query, initialRow: 0)
        try window.insert(client.items, at: 0, keeping: [])
        client.window = window
        browser.navigate(to: location)
        await browser.loadPending()
        #expect(sizes[location] == .unmeasured)
        #expect(browser.item(at: 0)?.id == "empty")
        #expect(browser.visibleItems.first?.id == "empty")
        #expect(!browser.canSortAndGroupLocally)
        #expect(browser.sortSpec.primaryKey?.key == .size)
        #expect(browser.sortSpec.primaryKey?.direction == .desc)
    }

    @Test func manualPolicyIsScopedAndRefreshBypassesDeferral() async throws {
        let policies = DirectorySizePolicies(defaults: nil)
        let location = try #require(folder("manual").destination)
        let source = try #require(location.fileLocation?.source)
        policies[source] = .manual
        var other = source
        other.instanceID = "second"
        #expect(policies[other] == .default)
        other = source
        other.sourceID = "another"
        policies[other] = .automatic
        #expect(policies[source] == .manual)
        let sizes = DirectorySizes()
        let client = Client()
        sizes.measure(location, using: client, policy: policies[source])
        #expect(client.requests.isEmpty)
        #expect(sizes[location].label == "未计算")
        await sizes.measure(location, using: client, policy: policies[source], refresh: true)?.value
        let request = try #require(client.requests.first)
        #expect(request.policy == .manual && request.refresh)
        #expect(request.location == location.fileLocation)
        #expect(sizes[location].bytes == 120)
        policies[source] = .default
        await sizes.measure(location, using: client, policy: policies[source])?.value
        #expect(sizes[location] == .unmeasured)
        #expect(client.requests.count == 2)
    }

    @Test func sharedScanRejectsLateReplyAfterCancelAndRefresh() async throws {
        let client = Client()
        let location = try #require(folder("slow").destination)
        let sizes = DirectorySizes()
        let (started, signal) = AsyncStream<Void>.makeStream()
        var resume: CheckedContinuation<Void, Never>?
        client.beforeReply = {
            await withCheckedContinuation { continuation in
                resume = continuation
                signal.finish()
            }
        }
        let first = try #require(sizes.measure(location, using: client, policy: .automatic))
        for await _ in started {}
        #expect(sizes[location].label == "计算中…")
        #expect(sizes[location].bytes == nil)
        let second = sizes.measure(location, using: client, policy: .automatic)
        #expect(first == second)
        sizes.cancel(location)
        #expect(first.isCancelled)
        #expect(sizes[location].label == "已取消")
        client.beforeReply = nil
        await sizes.measure(location, using: client, policy: .automatic, refresh: true)?.value
        resume?.resume()
        await first.value
        #expect(client.requests.count == 2)
        #expect(sizes[location].bytes == 120)
        sizes.invalidate()
        #expect(sizes[location] == .unmeasured)
    }
}
