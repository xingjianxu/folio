import Foundation
import Testing
@testable import Folio

@MainActor
struct DirectoryActivationTests {
    @Test func columnPreviewRejectsSamePathReplacementOnFirstRead() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            browser.focusRow(folder.id)
            let link = try #require(BrowserColumnLink(browser, items: browser.visibleItems))
            try replace(folder, in: root)

            var path = BrowserColumnPath()
            path.update(browser, link: link)
            let child = try #require(path.child)
            await child.state.loadPending()

            #expect(child.state.failedLocation == folder.destination)
            #expect(child.state.visibleItems.isEmpty)
            #expect(child.state.currentLocation == nil)
            #expect(browser.currentLocation == link.parent)
        }
    }

    @Test func columnAdoptionRejectsReplacementAfterPreviewRefreshes() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            browser.focusRow(folder.id)
            let link = try #require(BrowserColumnLink(browser, items: browser.visibleItems))
            var path = BrowserColumnPath()
            path.update(browser, link: link)
            let child = try #require(path.child)
            await child.state.loadPending()
            #expect(child.matchesDirectory)

            try replace(folder, in: root)
            child.state.retryLoad()
            await child.state.loadPending()
            let replacementItem = try #require(child.state.visibleItems.first)
            #expect(!child.matchesDirectory)
            path.choose(replacementItem, in: child, browser: browser)

            #expect(browser.currentLocation == link.parent)
            #expect(browser.focusedID == folder.id)
        }
    }

    @Test func treeNodeRejectsReplacementWhileExplicitPathCanStillOpenIt() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let originalLocation = try #require(browser.currentLocation)
            let tree = DirectoryTree(roots: [originalLocation])
            let top = try #require(tree.roots.first)
            await top.expand(using: browser.localFiles)
            let child = try #require(top.children.first)
            let folder = try #require(browser.visibleItems.first { $0.destination == child.location })
            try replace(folder, in: root)

            child.open(in: browser)
            await browser.loadPending()
            #expect(browser.failedLocation == child.location)
            #expect(browser.currentLocation == originalLocation)

            browser.navigate(to: child.location)
            await browser.loadPending()
            #expect(browser.currentLocation == child.location)
            #expect(browser.visibleItems.map(\.name) == ["Replacement.txt"])
        }
    }

    @Test func springNavigationRetainsPreviewedIdentityThroughAcceptedDrop() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let originalLocation = try #require(browser.currentLocation)
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            let resource = try #require(folder.resource)
            let localFiles = try #require(browser.localFiles)
            let pane = PaneState(browser: browser)
            let spring = SpringNavigation()
            let view = ObjectIdentifier(pane)

            spring.enter(1, view: view, in: pane)
            await spring.open(resource, from: view, using: localFiles)
            try #require(spring.browser(in: pane).currentLocation == folder.destination)
            try #require(spring.beginSubmission(from: view))

            try replace(folder, in: root)
            spring.finish(1, accepted: true)
            await browser.loadPending()

            #expect(browser.failedLocation == folder.destination)
            #expect(browser.currentLocation == originalLocation)
        }
    }

    private func replace(_ folder: BrowserItem, in root: URL) throws {
        let location = root.appending(path: folder.name)
        try FileManager.default.moveItem(at: location, to: root.appending(path: "Moved"))
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: false)
        try Data().write(to: location.appending(path: "Replacement.txt"))
    }
}
