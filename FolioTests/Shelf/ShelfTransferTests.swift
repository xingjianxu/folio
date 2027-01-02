import Foundation
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ShelfTransferTests {
    private func session(for browser: BrowserState, in root: URL) throws -> ShelfSession {
        let store = try ShelfStore(url: root.deletingLastPathComponent().appending(path: "shelves.json"))
        let session = ShelfSession(store: store, window: WindowSession())
        let pane = PaneState(browser: browser)
        session.window.workspace.layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
        return session
    }

    @Test(arguments: [TransferKind.copy, .move])
    func conflictingJobRetainsFlatMembersAfterClearingAndChangingSelection(_ kind: TransferKind) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["top.txt", "unrelated.txt"]) { browser, root in
            let session = try session(for: browser, in: root)
            let localFiles = try #require(browser.localFiles)
            let target = try #require(browser.visibleItems.first { $0.name == "subfolder" }?.resource)
            let other = root.appending(path: "other")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            let nested = other.appending(path: "nested.txt")
            try Data("nested".utf8).write(to: nested)
            browser.showFlat(FlatOptions())
            await browser.loadPending()
            let top = try #require(browser.visibleItems.first { $0.name == "top.txt" })
            let child = try #require(browser.visibleItems.first { $0.name == "nested.txt" })
            let unrelated = try #require(browser.visibleItems.first { $0.name == "unrelated.txt" })
            await session.collect([child, top], into: session.current.id, in: session.window.space)
            let output = root.appending(path: "subfolder")
            try Data("existing".utf8).write(to: output.appending(path: "nested.txt"))
            let transfer = try #require(ShelfTransfer(kind, in: session))
            browser.select([unrelated.id])
            #expect(transfer.summary == "nested.txt、top.txt")
            try await transfer.submit(to: target, timing: .preScan)
            let jobs = try await localFiles.actions.listJobs(activeOnly: false)
            try #require(jobs.count == 1)
            let waiting = try await localFiles.actions.watch(jobs[0]) { $0.summary.state != .waiting }
            try #require(waiting.summary.state == .waiting)
            let conflict = try #require(waiting.conflicts.first?.conflict)
            try await session.store.edit(session.current.id) { $0.clear() }
            await session.collect([unrelated], into: session.current.id, in: session.window.space)
            browser.closeFlat()
            await browser.loadPending()
            _ = try await localFiles.actions.resolve(conflict, in: waiting.summary, decision: .keepBoth)
            let done = try await localFiles.actions.watch(jobs[0])
            #expect(done.summary.state == .succeeded)
            #expect(done.items.count == 2)
            #expect(try Data(contentsOf: output.appending(path: "nested 2.txt")) == Data("nested".utf8))
            #expect(try Data(contentsOf: output.appending(path: "nested.txt")) == Data("existing".utf8))
            #expect(try Data(contentsOf: output.appending(path: "top.txt")) == Data())
            #expect(!FileManager.default.fileExists(atPath: output.appending(path: "unrelated.txt").path))
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "unrelated.txt").path))
            for original in [nested, root.appending(path: "top.txt")] {
                #expect(FileManager.default.fileExists(atPath: original.path) == (kind == .copy))
            }
        }
    }

    @Test func selectingAnEntirePagedResultCannotExpandTheShelf() async throws {
        let names = (0..<769).map { "z\($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, root in
            let session = try session(for: browser, in: root)
            let actions = try #require(browser.localFiles?.actions)
            let destination = try #require(browser.visibleItems.first { $0.name == "subfolder" }?.resource)
            let member = try #require(browser.visibleItems.first { $0.kind == .file })
            await session.collect([member], into: session.current.id, in: session.window.space)
            browser.useSelectionTool(.all)
            try #require(browser.resultSelection != nil)
            let plan = try #require(ShelfTransfer(.copy, in: session))
            #expect(plan.count == 1)
            #expect(plan.problem(destination: browser.directory?.resource)?.contains("原文件夹") == true)
            try await plan.submit(to: destination)
            let job = try #require(try await actions.listJobs(activeOnly: false).first)
            let done = try await actions.watch(job)
            #expect(done.summary.state == .succeeded)
            let copied = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "subfolder").path)
            #expect(copied == [member.name])
        }
    }

    @Test func mixedInstancesAndForeignTargetNeverSubmitAPartialBatch() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["a", "b"]) { browser, root in
            let session = try session(for: browser, in: root)
            let actions = try #require(browser.localFiles?.actions)
            let a = try #require(browser.visibleItems.first { $0.name == "a" })
            var b = try #require(browser.visibleItems.first { $0.name == "b" }?.resource)
            var destination = try #require(browser.visibleItems.first { $0.name == "subfolder" }?.resource)
            await session.collect([a], into: session.current.id, in: session.window.space)
            destination.id.source.instanceID = "other"
            b.id.source.instanceID = "other"
            for kind in [TransferKind.copy, .move] {
                let plan = try #require(ShelfTransfer(kind, in: session))
                #expect(plan.problem(destination: destination)?.contains("实例") == true)
                await #expect(throws: ActionFailure.self) { try await plan.submit(to: destination) }
            }
            try await session.store.edit(session.current.id) { _ = try $0.collect([b]) }
            #expect(ShelfTransfer.unavailableReason(in: session)?.contains("实例") == true)
            #expect(ShelfTransfer(.copy, in: session) == nil)
            #expect(ShelfTransfer(.move, in: session) == nil)
            #expect(try await actions.listJobs(activeOnly: false).isEmpty)
        }
    }

    @Test func missingOrReplacedMemberAndChangedShelfRejectEntireBatch() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["valid", "stale"]) { browser, root in
            let session = try session(for: browser, in: root)
            let actions = try #require(browser.localFiles?.actions)
            let destination = try #require(browser.visibleItems.first { $0.name == "subfolder" }?.resource)
            await session.collect(browser.visibleItems.filter { $0.kind == .file }, into: session.current.id, in: session.window.space)
            let plan = try #require(ShelfTransfer(.move, in: session))
            let file = root.appending(path: "stale")
            try FileManager.default.moveItem(at: file, to: root.appending(path: "old"))
            for reason in ["失效", "更改"] {
                do {
                    try await plan.submit(to: destination)
                    Issue.record("无效输入不应创建任务")
                } catch let error as ActionFailure {
                    #expect(error.localizedDescription.contains("stale"))
                    #expect(error.localizedDescription.contains(reason))
                }
                try Data("replacement".utf8).write(to: file)
            }
            try await session.store.edit(session.current.id) { $0.clear() }
            #expect(plan.problem(destination: destination)?.contains("暂存区内容已更改") == true)
            await #expect(throws: ActionFailure.self) { try await plan.submit(to: destination) }
            #expect(try await actions.listJobs(activeOnly: false).isEmpty)
            #expect(try Data(contentsOf: file) == Data("replacement".utf8))
            #expect(try Data(contentsOf: root.appending(path: "valid")) == Data())
        }
    }

    @Test func lockedTargetCannotBeRedirectedReplacedOrClosed() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["source"]) { browser, root in
            let session = try session(for: browser, in: root)
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "source" })
            let destination = try #require(browser.visibleItems.first { $0.name == "subfolder" }?.resource)
            let layout = session.window.workspace.layout
            let a = layout.activePane
            let b = PaneState(browser: BrowserState(client: localFiles))
            b.browser.navigate(to: destination.transferLocation)
            await b.browser.loadPending()
            layout.restore(.split(PaneDivider(axis: .horizontal), first: .leaf(.browser(a)), second: .leaf(.browser(b))),
                           active: a.id, target: b.id, lockedTargetID: b.id)
            await session.collect([item], into: session.current.id, in: session.window.space)
            let plan = try #require(ShelfTransfer(.copy, in: session))
            #expect(plan.fixedDestination?.id == destination.id)
            #expect(plan.pickerOrigin == nil)
            #expect(plan.problem(destination: browser.directory?.resource) != nil)
            let folder = root.appending(path: "subfolder")
            try FileManager.default.moveItem(at: folder, to: root.appending(path: "old"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            await #expect(throws: ActionFailure.self) { try await plan.submit(to: destination) }
            layout.close(b)
            #expect(ShelfTransfer.unavailableReason(in: session)?.contains("关闭") == true)
            #expect(ShelfTransfer(.move, in: session) == nil)
            await #expect(throws: ActionFailure.self) { try await plan.submit(to: destination) }
            #expect(try await localFiles.actions.listJobs(activeOnly: false).isEmpty)
        }
    }
}
