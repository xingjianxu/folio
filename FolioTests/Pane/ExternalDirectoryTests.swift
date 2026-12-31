import Foundation
import Testing
@testable import Folio

@MainActor
struct ExternalDirectoryTests {
    @Test func openingBeforeTheFirstReadReusesOnlyAnUnrestoredTab() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let original = try #require(browser.savedBrowser)
            let folder = root.appending(path: "subfolder")
            let target = try #require(original.location.replacingPath(LocalFiles.path(of: folder)))
            let fresh = PaneState(browser: BrowserState(locationTabOf: browser))
            fresh.openExternalDirectory(folder)
            fresh.openExternalDirectory(folder)
            #expect(fresh.tabs.count == 1)
            await fresh.browser.loadPending()
            #expect(fresh.browser.currentLocation == target)

            let restored = PaneState(browser: BrowserState(locationTabOf: browser))
            restored.browser.restore(original)
            restored.openExternalDirectory(root)
            #expect(restored.tabs.count == 1)
            restored.openExternalDirectory(folder)
            #expect(restored.tabs.count == 2)
            #expect(restored.tabs.first?.browser.savedBrowser?.location == original.location)
            await restored.browser.loadPending()
            #expect(restored.browser.currentLocation == target)
        }
    }

    @Test func rapidRequestsKeepSeparateTabsAndTheOriginalSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Keep.txt"]) { browser, root in
            let pane = PaneState(browser: browser)
            let item = try #require(browser.visibleItems.first { $0.name == "Keep.txt" })
            browser.select([item.id])
            pane.openExternalDirectory(root)
            #expect(pane.tabs.count == 1)
            let other = root.appending(path: "资料 #1")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            let folder = root.appending(path: "subfolder")
            pane.openExternalDirectory(folder)
            pane.openExternalDirectory(other)
            pane.openExternalDirectory(other)
            try #require(pane.tabs.count == 3)
            #expect(browser.selectedIDs == [item.id])
            for (tab, url) in zip(pane.tabs.dropFirst(), [folder, other]) {
                #expect(tab.browser.tabTitle == url.lastPathComponent)
                #expect(tab.browser.savedBrowser?.location.fileLocation?.address.local.path == LocalFiles.path(of: url))
                await tab.browser.loadPending()
                #expect(tab.browser.currentLocation?.fileLocation?.address.local.path == LocalFiles.path(of: url))
            }
        }
    }
}
