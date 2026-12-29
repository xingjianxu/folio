import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ListRefreshTests {
    private final class Client: DirectoryClient {
        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            let items = (0..<DirectoryWindow.size).map {
                BrowserItem(id: "\($0)", name: "\(query.text) row \($0)", kind: .file)
            }
            var window = DirectoryWindow(version: query.text.isEmpty ? 1 : 2, total: 1024,
                                         query: query, initialRow: 0)
            try window.insert(items, at: 0, keeping: [0])
            return BrowserDirectory(location: BrowserLocation(id: "fixture"), name: "fixture",
                                    items: items, window: window)
        }
    }

    @MainActor private final class Counts {
        var evaluations = 0
        var firstName: String?
        var restored: [BrowserFileList.Row] = []
    }

    // Replay the two original task dependencies and the production modifiers with
    // the same parent and the same data. Count parent evaluations, not drawn frames.
    private struct TaskHost: View {
        let browser: BrowserState
        let counts: Counts
        let isolated: Bool

        var body: some View {
            let name = browser.visibleItems.first?.name
            let _ = counts.evaluations += 1
            let _ = counts.firstName = name
            if isolated {
                Text(name ?? "")
                    .modifier(BrowserScrollRestoration(browser: browser) { counts.restored.append($0) })
                    .modifier(BrowserPrefetchTask(browser: browser))
            } else {
                Text(name ?? "")
                    .task(id: browser.directory?.window?.version) { [anchor = browser.scrollAnchor] in
                        _ = anchor
                    }
                    .task(id: browser.prefetchID) { await browser.prefetch() }
            }
        }
    }

    @Test func scrollingOnlyInvalidatesTasksAndContentStillUpdates() async throws {
        let browser = BrowserState(client: Client())
        await browser.loadPending()
        browser.scrollAnchor = "7"
        let before = Counts()
        let after = Counts()
        let host = NSHostingView(rootView: VStack {
            TaskHost(browser: browser, counts: before, isolated: false)
            TaskHost(browser: browser, counts: after, isolated: true)
        })
        let frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        // Simulate the first native viewport report before restoration resumes.
        browser.scrollAnchor = "0"
        func waitForRestoration(_ count: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while after.restored.count < count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
                host.layoutSubtreeIfNeeded()
            }
        }
        try await waitForRestoration(1)
        try #require(after.restored == [.position(7)])
        host.layoutSubtreeIfNeeded()

        func measure(_ rows: [Int]) -> [Int] {
            let start = [before.evaluations, after.evaluations]
            for row in rows {
                browser.showRows(row..<(row + 8))
                host.layoutSubtreeIfNeeded()
            }
            return [before.evaluations - start[0], after.evaluations - start[1]]
        }

        let anchors = measure(Array(10..<42))
        // Move between unloaded blocks. The anchor stays nil, only the plan changes.
        browser.showRows(256..<264)
        host.layoutSubtreeIfNeeded()
        let plans = measure((0..<16).map { $0.isMultiple(of: 2) ? 640 : 256 })
        print("List parent evaluations [baseline, isolated] anchors=\(anchors) plans=\(plans)")
        #expect(anchors == [32, 0])
        #expect(plans == [16, 0])
        #expect(after.restored == [.position(7)])

        browser.updateFilter("new")
        await browser.loadPending()
        host.layoutSubtreeIfNeeded()
        try await waitForRestoration(2)
        #expect(after.firstName == "new row 0")
        #expect(before.firstName == after.firstName)
        #expect(after.restored == [.position(7), .position(0)])
    }
}
