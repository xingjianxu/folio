import Foundation
import Testing
@testable import Folio

@MainActor
struct ResultSelectionTests {
    @Test func transferFreezesTheFilteredResultAndRequiresRefreshAfterEviction() async throws {
        let names = (0..<769).map { "z\($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, folder in
            let localFiles = try #require(browser.localFiles)
            let destination = try #require(browser.item(at: 0)?.resource)
            try #require(destination.displayName == "subfolder")
            browser.updateFilter("txt")
            await browser.loadPending()
            try #require(browser.matchCount == names.count)
            let first = try #require(browser.item(at: 0))
            let second = try #require(browser.item(at: 1))
            browser.selectionMode = .checkbox
            browser.useSelectionTool(.all)
            browser.setChecked(false, for: first.id)
            let earlier = try #require(PaneTransfer(.move, source: browser, target: nil))
            browser.setChecked(false, for: second.id)
            #expect(earlier.problem(destination: destination)?.contains("重新选择") == true)
            let transfer = try #require(PaneTransfer(.copy, source: browser, target: nil))
            #expect(transfer.selection.count == 767)
            #expect(transfer.selection.items.isEmpty)
            #expect(transfer.selection.result?.request.excludedRows == [0, 1])
            try await transfer.submit(to: destination)
            try Data().write(to: folder.appending(path: "late.txt"))
            let jobs = try await localFiles.actions.listJobs(activeOnly: false)
            try #require(jobs.count == 1)
            #expect(jobs[0].selectedCount == 767)
            let result = try await localFiles.actions.watch(jobs[0]) { snapshot in
                #expect(snapshot.items.isEmpty)
                return true
            }
            #expect(result.summary.state == .succeeded)
            let copied = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "subfolder").path)
            #expect(Set(copied) == Set(names).subtracting([first.name, second.name]))
            // The pane has not received events in this fixture. The localFiles
            // must still reject a new request for the expired version.
            for _ in 0..<16 {
                _ = try await localFiles.list(DirectoryQuery(location: destination.transferLocation,
                                                         ascending: true, text: "", locate: false))
            }
            do {
                try await transfer.submit(to: destination)
                Issue.record("Accepted an expired selection")
            } catch let error as ActionFailure {
                #expect(error.localizedDescription.contains("刷新"))
            }
            #expect(try await localFiles.actions.listJobs(activeOnly: false).count == 1)
        }
    }
}
