import Foundation
import Testing
@testable import Folio

@MainActor
struct FlatBrowserTests {
    @Test func conditionsAndSelectionSurviveGroupingDensityAndSort() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["same.txt", "other.jpg"]) { browser, root in
            let original = try #require(browser.visibleItems.first { $0.name == "same.txt" })
            browser.select([original.id])
            browser.updateFilter("same")
            await browser.loadPending()
            let child = root.appending(path: "subfolder")
            let files = FileManager.default
            for path in ["same.txt", "z.txt", ".hidden.txt", "ignored/file.txt", "deep/file.txt"] {
                let url = child.appending(path: path)
                try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
            }
            var options = FlatOptions(depth: "2", excluded: "subfolder/ignored, build", extensions: ".TXT，pdf")
            browser.showFlat(options)
            await browser.loadPending()
            #expect(browser.visibleItems.map(\.name) == ["same.txt", "same.txt", "z.txt"])
            #expect(browser.visibleItems.compactMap { $0.flatOrigin?.label } == [root.path, child.path, child.path])
            browser.useSelectionTool(.all)
            let ids = browser.selectedIDs
            #expect(ids.count == 3 && browser.resultSelection == nil)
            options.mode = .grouped
            browser.showFlat(options)
            await browser.loadPending()
            browser.rowZoom = 1
            browser.reverseSortOrder()
            #expect(browser.requestID == nil && browser.flatOptions == options)
            #expect(browser.selectedIDs == ids)
            #expect(browser.selectedItems.map(\.name) == ["same.txt", "z.txt", "same.txt"])
            #expect(browser.visibleItems.compactMap { $0.flatOrigin?.beginsGroup } == [true, true, false])
            options.depth = ""
            browser.showFlat(options)
            await browser.loadPending()
            #expect(browser.visibleItems.filter { $0.name == "file.txt" }.map { $0.flatOrigin?.label }
                    == [child.appending(path: "deep").path])
            browser.toggleHiddenItems()
            await browser.loadPending()
            #expect(browser.visibleItems.contains { $0.name == ".hidden.txt" })
            browser.closeFlat()
            await browser.loadPending()
            #expect(browser.subscriptionID != nil && !browser.canGoBack && browser.isAscending)
            #expect(!browser.showsHiddenItems && browser.filterQuery == "same")
            #expect(browser.visibleItems.map(\.id) == [original.id])
            #expect(browser.selectedIDs == [original.id])
        }
    }

    @Test func locateExactResourceBeyondFirstPageAndRejectReplacement() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["zz.txt"]) { browser, root in
            let child = root.appending(path: "subfolder")
            for i in 0..<150 { try Data().write(to: child.appending(path: "a\(i).jpg")) }
            let nested = child.appending(path: "zz.txt")
            try Data().write(to: nested)
            browser.showFlat(FlatOptions(extensions: "txt"))
            await browser.loadPending()
            let item = try #require(browser.visibleItems.first { $0.flatOrigin?.label == child.path })
            browser.select([item.id])
            browser.showFlatOrigin()
            await browser.loadPending()
            #expect(browser.currentLocation?.fileLocation?.address.local.path == Data(child.path.utf8))
            #expect(browser.flatOptions == nil && browser.revealID == item.id)
            #expect(browser.selectedItems.first?.resource?.address == item.resource?.address)
            #expect(browser.goBack())
            await browser.loadPending()
            browser.showFlat(FlatOptions(extensions: "txt"))
            await browser.loadPending()
            browser.select([item.id])
            try FileManager.default.moveItem(at: nested, to: child.appending(path: "old"))
            try Data().write(to: nested)
            browser.showFlatOrigin()
            await browser.loadPending()
            #expect(browser.errorMessage != nil && browser.flatOptions != nil)
            #expect(browser.currentLocation?.fileLocation?.address.local.path == Data(root.path.utf8))
            browser.closeFlat()
            await browser.loadPending()
            #expect(browser.errorMessage == nil && browser.flatOptions == nil)
        }
    }

    @Test func batchTransferUsesOriginalAddressesAcrossDirectories() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["top.txt"]) { browser, root in
            let target = try #require(browser.visibleItems.first { $0.name == "subfolder" }?.resource)
            let child = root.appending(path: "other")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            try Data("nested".utf8).write(to: child.appending(path: "nested.txt"))
            browser.showFlat(FlatOptions())
            await browser.loadPending()
            browser.useSelectionTool(.all)
            let transfer = try #require(PaneTransfer(.copy, source: browser, target: nil))
            #expect(transfer.selection.count == 2 && transfer.selection.result == nil)
            try await transfer.submit(to: target)
            let actions = try #require(browser.localFiles?.actions)
            let job = try #require(try await actions.listJobs(activeOnly: false).first)
            let done = try await actions.watch(job) { _ in true }
            #expect(done.summary.state == .succeeded)
            let copy = root.appending(path: "subfolder")
            #expect(try Data(contentsOf: copy.appending(path: "nested.txt")) == Data("nested".utf8))
            #expect(try Data(contentsOf: copy.appending(path: "top.txt")) == Data())
        }
    }

    private final class Stream: FlatDirectoryClient {
        var afterBatch: () -> Void = {}
        var started = false
        var fail = false
        var root: FolioResource {
            var resource = FolioResource()
            resource.id.source.instanceID = "fixture"
            resource.id.source.sourceID = "local"
            resource.id.objectID = "root"
            resource.address.local.kind = .directory
            resource.address.local.path = Data("/fixture".utf8)
            resource.displayName = "fixture"
            return resource
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            BrowserDirectory(location: root.transferLocation, name: root.displayName, items: [], resource: root)
        }

        func listFlat(_ request: FlatDirectoryQuery,
                      receive: (FolioFlatBatch) async throws -> Bool) async throws {
            started = true
            if fail { throw DirectoryFailure(.accessDenied) }
            var batch = FolioFlatBatch()
            var item = root
            item.address.local.path += Data([47, 255, 47, 97])
            item.address.local.kind = .file
            item.displayName = "a"
            item.id.objectID = "nested"
            batch.entries = [item]
            guard try await receive(batch) else { return }
            afterBatch()
            batch.entries = []
            var failure = FolioEntryFailure()
            failure.error = .accessDenied
            batch.failures = [failure]
            _ = try await receive(batch)
        }
    }

    @Test func progressiveScanIgnoresLateFailureAndHandlesDeniedRoot() async throws {
        let stream = Stream()
        let browser = BrowserState(client: stream)
        await browser.loadPending()
        let root = stream.root.address.local.path
        stream.afterBatch = {
            #expect(browser.requestID != nil)
            #expect(browser.visibleItems.first?.flatOrigin?.path == root + [47, 255])
            browser.closeFlat()
        }
        browser.showFlat(FlatOptions())
        await browser.loadPending()
        #expect(stream.started && browser.flatOptions == nil && browser.requestID != nil)
        await browser.loadPending()
        #expect(browser.directory?.warning == nil && browser.visibleItems.isEmpty)
        stream.afterBatch = {}
        browser.showFlat(FlatOptions())
        await browser.loadPending()
        #expect(browser.directory?.warning != nil && browser.visibleItems.count == 1)
        stream.fail = true
        browser.retryLoad()
        await browser.loadPending()
        #expect(browser.errorMessage != nil && browser.visibleItems.isEmpty)
        browser.closeFlat()
        await browser.loadPending()
        #expect(browser.flatOptions == nil && browser.errorMessage == nil)
        #expect(!BrowserState(items: []).canShowFlat)
    }

    @Test func invalidConditionsAreRejectedBeforeTheScan() {
        let location = Stream().root.transferLocation.fileLocation!
        for options in [FlatOptions(depth: "-1"), FlatOptions(excluded: "../elsewhere"),
                        FlatOptions(extensions: "tar.gz")] {
            #expect(throws: DirectoryFailure.self) { try options.request(at: location) }
        }
    }
}
