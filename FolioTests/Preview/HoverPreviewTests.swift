#if os(macOS)
import Foundation
import Testing
@testable import Folio

@MainActor
struct HoverPreviewTests {
    @Test func optInIsPerProfileAndResettable() throws {
        let settings = SettingsStore(url: nil)
        let first = settings.active.id
        #expect(settings.active[.hoverPreview] == .flag(false))
        try settings.update([.hoverPreview: .flag(true)])
        try settings.createProfile(name: "Other")
        #expect(settings.active[.hoverPreview] == .flag(false))
        try settings.selectProfile(first)
        #expect(settings.active[.hoverPreview] == .flag(true))
        try settings.reset(.views)
        #expect(settings.active[.hoverPreview] == .flag(false))
    }

    // The hover timer and the assertion both resume on the main actor.
    // A busy actor may not start the timer until after the caller has yielded.
    private func waitForPresentation(_ session: HoverPreviewSession) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while session.presentation == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func sweepCannotPresentAndAnOldExitCannotCancelTheCurrentRow() async throws {
        let session = HoverPreviewSession(delay: .milliseconds(50))
        let first = BrowserItem(id: "A", name: "A", kind: .file)
        let second = BrowserItem(id: "B", name: "B", kind: .file)
        for i in 0..<100 {
            session.move(over: i.isMultiple(of: 2) ? first : second, at: CGPoint(x: 2, y: i))
        }
        session.leave(second)
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.presentation == nil)
        session.move(over: first, at: .zero)
        session.move(over: second, at: .zero)
        session.leave(first)
        #expect(session.presentation == nil)
        try await waitForPresentation(session)
        let shown = try #require(session.presentation)
        #expect(shown.item.id == second.id)
        session.move(over: second, at: CGPoint(x: 25, y: 0))
        #expect(session.presentation?.id == shown.id)
        session.leave(second)
        #expect(session.presentation == nil)
    }

    @Test func stablePositionAndCancellationGateEvenOneWideRow() async throws {
        let session = HoverPreviewSession(delay: .milliseconds(50))
        let item = BrowserItem(id: "A", name: "A", kind: .file)
        session.move(over: item, at: .zero)
        session.move(over: item, at: CGPoint(x: 80, y: 2))
        session.move(over: item, at: CGPoint(x: 81, y: 2))
        try await waitForPresentation(session)
        #expect(session.presentation?.point == CGPoint(x: 80, y: 2))
        session.cancel()
        #expect(session.presentation == nil)
        session.move(over: item, at: .zero)
        session.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.presentation == nil)
    }

    @Test func cardStaysInsideNarrowListAndAwayFromThePointer() {
        let size = CGSize(width: 192, height: 245)
        for point in [CGPoint.zero, CGPoint(x: 180, y: 128), CGPoint(x: 20, y: 240)] {
            let card = HoverPreviewOverlay.frame(near: point, in: size)
            #expect(CGRect(origin: .zero, size: size).contains(card))
            #expect(!card.contains(point))
        }
    }

    @Test func textIsLimitedAndDeniedOrReplacedFilesCannotBeRead() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Notes.txt", "Other.pdf"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let text = try #require(browser.visibleItems.first { $0.name == "Notes.txt" })
            try Data(String(repeating: "字", count: 1024).utf8).write(to: root.appending(path: text.name))
            guard case .text(let value) = try await HoverPreviewContent.load(text, localFiles: localFiles, scale: 1) else {
                Issue.record("Missing text")
                return
            }
            #expect(value.count == 512)
            #expect(localFiles.context.localReads.isEmpty)
            var denied = text
            denied.resource?.capabilities.read = false
            await #expect(throws: ActionFailure.self) {
                try await HoverPreviewContent.load(denied, localFiles: localFiles, scale: 1)
            }
            let pdf = try #require(browser.visibleItems.first { $0.name == "Other.pdf" })
            let file = root.appending(path: pdf.name)
            try FileManager.default.moveItem(at: file, to: root.appending(path: "Moved.pdf"))
            try Data().write(to: file)
            await #expect(throws: ActionFailure.self) {
                try await HoverPreviewContent.load(pdf, localFiles: localFiles, scale: 1)
            }
        }
    }

    @Test func folderAndArchiveShowOnlyTheFirstFourNamesWithoutOpeningThem() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Note.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            for i in 0..<9 {
                try Data().write(to: root.appending(path: folder.name).appending(path: "\(i).txt"))
            }
            guard case let .summary(total, names) = try await HoverPreviewContent.load(folder, localFiles: localFiles, scale: 1)
            else { Issue.record("Missing directory summary"); return }
            #expect(total == 9 && names == ["0.txt", "1.txt", "2.txt", "3.txt"])
            let plan = try ArchivePlan(.create(browser.visibleItems), browser: browser)
            let job = try await plan.submit(.init(name: "Example.zip"), destination: plan.origin)
            let done = try await localFiles.actions.watch(job.summary)
            try #require(done.summary.state == .succeeded)
            browser.retryLoad()
            await browser.loadPending()
            let zip = try #require(browser.visibleItems.first { $0.name == "Example.zip" })
            let before = browser.selectedIDs
            guard case let .summary(count, entries) = try await HoverPreviewContent.load(zip, localFiles: localFiles, scale: 1)
            else { Issue.record("Missing archive summary"); return }
            #expect(count == 2 && Set(entries) == ["Note.txt", "subfolder/"])
            #expect(browser.archive == nil && browser.selectedIDs == before)
        }
    }
}
#endif
