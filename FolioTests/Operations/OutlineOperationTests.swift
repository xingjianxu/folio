#if os(macOS)
import AppKit
import Testing
@testable import Folio

@MainActor
@Suite(.serialized)
struct OutlineOperationTests {
    private let files = FileManager.default

    private final class Handler: SystemFileOpening {
        var urls: [URL] = []
        var picker: (@MainActor () async -> URL?)?
        func chooseApplication() async -> URL? { await picker?() }
        func open(_ url: URL, with application: URL?) async throws -> URL? { urls.append(url); return nil }
    }

    private func expand(_ browser: BrowserState, _ folders: [BrowserItem]) async throws {
        for folder in folders { browser.setExpanded(true, item: folder) }
        for _ in 0..<300 where folders.contains(where: browser.isExpanding) {
            try await Task.sleep(for: .milliseconds(10))
        }
        for folder in folders {
            try #require(browser.isExpanded(folder) && !browser.isExpanding(folder))
            try #require(browser.outlineError(folder) == nil)
        }
    }

    private func fixture(count: Int, sameName: Bool = false,
                         _ body: @MainActor (BrowserState, URL, [BrowserItem], FolioResource) async throws -> Void) async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            for name in ["A", "B"] {
                let folder = root.appending(path: name)
                try files.createDirectory(at: folder, withIntermediateDirectories: false)
                for i in 0..<count {
                    let leaf = sameName ? "file-\(i)" : "\(name)-\(i)"
                    try Data("\(name)-\(i)".utf8).write(to: folder.appending(path: leaf))
                }
            }
            browser.retryLoad()
            await browser.loadPending()
            let folders = browser.visibleItems.filter { ["A", "B"].contains($0.name) }
            try #require(folders.count == 2)
            let out = try #require(browser.visibleItems.first { $0.name == "subfolder" }?.resource)
            try await expand(browser, folders)
            defer { browser.outline.reset() }
            try await body(browser, root, folders, out)
        }
    }

    @Test func twoPagedFoldersRemainOneSelectionAfterCacheEviction() async throws {
        try await fixture(count: 769) { browser, root, folders, out in
            let localFiles = try #require(browser.localFiles)
            browser.selectionMode = .checkbox
            browser.useSelectionTool(.all)
            await browser.prefetch()
            try #require(browser.selectedCount == 1541)
            for item in browser.selectedItems where item.kind == .directory {
                browser.setChecked(false, for: item.id)
            }
            let transfer = try #require(PaneTransfer(.copy, source: browser, target: nil))
            try #require(transfer.selection.count == 1538)
            let names = Set(["A", "B"].flatMap { prefix in (0..<769).map { "\(prefix)-\($0)" } })
            #expect(Set(transfer.selection.items.map(\.name)) == names)
            #expect(Set(transfer.selection.origins.map(\.displayName)) == Set(folders.map(\.name)))
            for _ in 0..<17 {
                _ = try await localFiles.list(.init(location: out.transferLocation, ascending: true, text: "", locate: false))
            }
            // Reject a selection change at the last suspension point. Even
            // with every frame uploaded there must be no accepted prefix.
            var checked = false
            let action = FileAction.copy(transfer.selection.items, to: out.transferLocation)
            await #expect(throws: ActionFailure.self) {
                try await localFiles.actions.submit(action) {
                    checked = true
                    throw ActionFailure.rejected(FileOperationBatch.stale)
                }
            }
            #expect(checked)
            #expect(try await localFiles.actions.listJobs(activeOnly: false).isEmpty)
            try await transfer.submit(to: out)
            let jobs = try await localFiles.actions.listJobs(activeOnly: false)
            try #require(jobs.count == 1)
            #expect(jobs[0].selectedCount == 1538)
            let result = try await localFiles.actions.watch(jobs[0])
            try #require(result.summary.state == .succeeded)
            let destination = root.appending(path: "subfolder")
            #expect(Set(try files.contentsOfDirectory(atPath: destination.path)) == names)
            for name in names {
                try #require(try Data(contentsOf: destination.appending(path: name)) == Data(name.utf8))
            }
        }
    }

    @Test func staleMembersBlockDeletionAndTransferBeforeSubmission() async throws {
        try await fixture(count: 50) { browser, root, _, out in
            let localFiles = try #require(browser.localFiles)
            let children = browser.visibleItems.filter { $0.kind == .file }
            try #require(children.count == 100)
            browser.select(Set(children.map(\.id)))
            let transfer = try #require(PaneTransfer(.move, source: browser, target: nil))
            let actions = localFiles.actions
            DeleteConfirmation.begin(in: browser)
            let deletion = try #require(browser.deletion)
            await deletion.prepare(in: browser, using: actions)
            try #require(deletion.phase == .ready)
            deletion.includePermanent = true
            // Keep the stale rows onscreen so preflight cannot rely on events.
            for branch in browser.outline.branches.values { branch.observer?.cancel() }
            for name in ["A", "B"] {
                let url = root.appending(path: "\(name)/\(name)-0")
                try files.moveItem(at: url, to: root.appending(path: "old-\(name)"))
                try Data("replacement".utf8).write(to: url)
            }
            await deletion.confirm(in: browser, using: actions)
            #expect(deletion.message?.contains("刷新") == true)
            deletion.cancel(in: browser)
            await #expect(throws: ActionFailure.self) { try await transfer.submit(to: out) }
            #expect(try await localFiles.actions.listJobs(activeOnly: false).isEmpty)
            for name in ["A", "B"] {
                let dir = root.appending(path: name)
                #expect(try files.contentsOfDirectory(atPath: dir.path).count == 50)
                #expect(try Data(contentsOf: dir.appending(path: "\(name)-0")) == Data("replacement".utf8))
            }
            #expect(try files.contentsOfDirectory(atPath: root.appending(path: "subfolder").path).isEmpty)
        }
    }

    @Test func dragClipboardAndDeleteShareOnlyOutermostRoots() async throws {
        try await fixture(count: 1, sameName: true) { browser, root, folders, out in
            let localFiles = try #require(browser.localFiles)
            let files = browser.visibleItems.filter { $0.kind == .file }
            try #require(files.count == 2)
            browser.select(Set(files.map(\.id)))
            let both = try #require(PaneTransfer(.copy, source: browser, target: nil))
            #expect(both.count == 2 && both.selection.items[0].name == both.selection.items[1].name)
            let parent = folders[0]
            browser.select(Set(files.map(\.id) + [parent.id]))
            let plan = try #require(PaneTransfer(.copy, source: browser, target: nil))
            #expect(plan.count == 2)
            #expect(plan.problem(destination: parent.resource) != nil)
            #expect(browser.selectedCount == 3)
            let drag = try #require(FileDrag(browser: browser, items: browser.selectedItems, right: false))
            #expect(drag.entries.count == 2)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            try #require(board.writeObjects(drag.entries))
            let clipboard = try FileClipboard.read(board)
            #expect(clipboard.sources.count == 2 && clipboard.covered.count == 1)
            let batch = try await clipboard.resolve(in: out.id.source, page: localFiles.page)
            let drop = BrowserDrop(source: out.id.source, button: .primary, modifiers: [.option], allowed: [.copy])
            let action = try await drop.action(.copy, preview: batch, to: out, page: localFiles.page)
            let accepted = try await localFiles.actions.submit(action)
            let done = try await localFiles.actions.watch(accepted.summary)
            #expect(done.summary.state == .succeeded)
            #expect(try Data(contentsOf: root.appending(path: "subfolder/A/file-0")) == Data("A-0".utf8))
            #expect(try Data(contentsOf: root.appending(path: "subfolder/file-0")) == Data("B-0".utf8))
            DeleteConfirmation.begin(in: browser)
            let deletion = try #require(browser.deletion)
            #expect(deletion.trash.count + deletion.permanent.count == 2)
            deletion.cancel(in: browser)
            #expect(browser.selectedCount == 3)
            try self.files.moveItem(at: root.appending(path: "A/file-0"), to: root.appending(path: "A/changed"))
            await #expect(throws: ActionFailure.self) {
                try await drop.action(.copy, preview: batch, to: out, page: localFiles.page)
            }
        }
    }

    @Test func sameNameChildrenReachOneConflictAndKeepBothOriginals() async throws {
        try await fixture(count: 1, sameName: true) { browser, root, _, out in
            let actions = try #require(browser.localFiles?.actions)
            let children = browser.visibleItems.filter { $0.kind == .file }
            browser.select(Set(children.map(\.id)))
            let plan = try #require(PaneTransfer(.copy, source: browser, target: nil))
            try await plan.submit(to: out)
            let jobs = try await actions.listJobs(activeOnly: false)
            try #require(jobs.count == 1)
            var conflicts = 0
            let done = try await actions.watch(jobs[0]) { update in
                if update.summary.state == .waiting {
                    let conflict = try #require(update.conflicts.first?.conflict)
                    conflicts += 1
                    _ = try await actions.resolve(conflict, in: update.summary, decision: .keepBoth)
                }
                return true
            }
            #expect(conflicts == 1 && done.summary.state == .succeeded)
            let folder = root.appending(path: "subfolder")
            let copies = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            #expect(Set(try copies.map { try Data(contentsOf: $0) }) == Set([Data("A-0".utf8), Data("B-0".utf8)]))
            for parent in ["A", "B"] {
                #expect(try Data(contentsOf: root.appending(path: "\(parent)/file-0")) == Data("\(parent)-0".utf8))
            }
        }
    }

    @Test func losingLastBranchDuringPickerCannotOpenOrMoveRemainingRows() async throws {
        try await fixture(count: 1) { browser, root, folders, _ in
            let a = try #require(folders.first { $0.name == "A" })
            let b = try #require(folders.first { $0.name == "B" })
            browser.setExpanded(false, item: b)
            let child = try #require(browser.visibleItems.first { $0.name == "A-0" })
            browser.select([child.id, b.id])
            let handler = Handler()
            let opener = BrowserOpen(handler: handler)
            let folder = root.appending(path: a.name)
            handler.picker = {
                do { try files.removeItem(at: folder) }
                catch { Issue.record(error) }
                browser.retryLoad()
                await browser.loadPending()
                return URL(filePath: "/Applications/Test.app")
            }
            await opener.begin(in: browser, method: .chooseApplication)?.value
            #expect(!browser.outlineActive && browser.outlineSelectionStale)
            #expect(browser.selectedIDs == [b.id])
            #expect(handler.urls.isEmpty)
            #expect(browser.openFailures?.items.count == 2)
            browser.openFailures = nil
            BrowserNameCommand.newFolder.begin(in: browser)
            let edit = try #require(browser.nameEdit)
            edit.draft.moveSelection = true
            edit.name = "new"
            await edit.submit(in: browser, opener: opener)
            #expect(edit.message == FileOperationBatch.stale)
            #expect(!files.fileExists(atPath: root.appending(path: "new").path))
            #expect(files.fileExists(atPath: root.appending(path: "B/B-0").path))
        }
    }

    @Test func childOpenPreviewAndRenameStayInOriginalPane() async throws {
        try await fixture(count: 1) { browser, root, _, _ in
            let location = browser.currentLocation
            let item = try #require(browser.visibleItems.first { $0.name == "B-0" })
            browser.select([item.id])
            let original = root.appending(path: "B/B-0")
            let preview = try #require(LocalPreview(browser: browser))
            #expect(preview.url(in: browser)?.path == original.path)
            let handler = Handler()
            let opener = BrowserOpen(handler: handler)
            await opener.begin(in: browser)?.value
            #expect(handler.urls.map(\.path) == [original.path])
            BrowserNameCommand.rename.begin(in: browser)
            let edit = try #require(browser.nameEdit)
            #expect(edit.folder == "B")
            edit.name = "renamed"
            await edit.submit(in: browser, opener: opener)
            try #require(browser.nameEdit == nil)
            for _ in 0..<300 where browser.selectedItems.first?.name != "renamed" {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(browser.currentLocation == location)
            #expect(browser.selectedItems.first?.name == "renamed")
            #expect(try Data(contentsOf: root.appending(path: "B/renamed")) == Data("B-0".utf8))
            #expect(!files.fileExists(atPath: root.appending(path: "renamed").path))
        }
    }
}
#endif
