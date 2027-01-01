import Foundation
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DeleteConfirmationTests {
    // Simulate a volume without Trash for B and C. File operations run in a private directory.
    @MainActor private final class Fixture: DirectoryClient {
        var directory: BrowserDirectory
        let root: URL
        let context: FolioContext
        lazy var browser = BrowserState(client: self)
        var actions: FileOperations { context.operations }

        init(directory: BrowserDirectory, root: URL, context: FolioContext) {
            self.directory = directory
            self.root = root
            self.context = context
            for index in self.directory.items.indices {
                self.directory.items[index].resource?.capabilities.restore = index == 0
            }
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            if query.text == "[" { throw DirectoryFailure(.invalidPattern) }
            return directory
        }

        func open(_ indices: Int...) async throws -> DeleteConfirmation {
            browser.select(Set(indices.map { directory.items[$0].id }))
            try #require(CommandResult.search("> 删除", in: browser).first).perform(in: browser)
            let deletion = try #require(browser.deletion)
            await deletion.prepare(in: browser, using: actions)
            try #require(deletion.phase == .ready)
            return deletion
        }
    }

    @Test(arguments: [false, true])
    func mixedSelectionRequiresExplicitOptIn(permanent: Bool) async throws {
        try await withFixture { fixture in
            let deletion = try await fixture.open(0, 1)
            #expect(deletion.trash.map(\.name) == ["A"])
            #expect(deletion.permanent.map(\.name) == ["B"])
            #expect(deletion.confirmTitle == "移入废纸篓 1 项")
            #expect(try await fixture.actions.listJobs(activeOnly: false).isEmpty)
            deletion.includePermanent = permanent
            if permanent { #expect(deletion.confirmTitle == "移入废纸篓 1 项，永久删除 1 项") }
            let token = NotificationCenter.default.addObserver(forName: .folioJobSubmitted, object: nil, queue: nil) { note in
                guard (note.object as? FolioJobSnapshot)?.summary.kind == .trash else { return }
                MainActor.assumeIsolated { fixture.browser.select([fixture.directory.items[1].id]) }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            await deletion.confirm(in: fixture.browser, using: fixture.actions)
            await deletion.confirm(in: fixture.browser, using: fixture.actions)
            #expect(fixture.browser.deletion == nil)
            let jobs = try await fixture.actions.listJobs(activeOnly: false)
            #expect(jobs.count == (permanent ? 2 : 1))
            #expect(jobs.filter { $0.kind == .trash }.count == 1)
            #expect(try Data(contentsOf: fixture.context.dataDirectory.appending(path: "Studio/A")) == Data("A".utf8))
            let names = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted()
            #expect(names == (permanent ? ["C"] : ["B", "C"]))
        }
    }

    @Test func explicitPermanentDeleteUsesOneConfirmationAndSkipsTrash() async throws {
        try await withFixture { fixture in
            let browser = fixture.browser
            let context = CommandContext(browser: browser)
            #expect(!BrowserCommand.permanentDelete.isAvailable(in: context))
            browser.select(Set(fixture.directory.items.prefix(2).map(\.id)))
            let command = BrowserCommand.permanentDelete

            command.perform(in: context)
            let cancelled = try #require(browser.deletion)
            await cancelled.prepare(in: browser, using: fixture.actions)
            #expect(cancelled.canConfirm)
            cancelled.cancel(in: browser)
            await cancelled.confirm(in: browser, using: fixture.actions)
            #expect(try await fixture.actions.listJobs(activeOnly: false).isEmpty)

            command.perform(in: context)
            let deletion = try #require(browser.deletion)
            await deletion.prepare(in: browser, using: fixture.actions)
            #expect(deletion.trash.isEmpty && deletion.permanent.map(\.name) == ["A", "B"])
            #expect(deletion.canConfirm && !deletion.includePermanent)
            #expect(deletion.confirmTitle == "永久删除 2 项")
            await deletion.confirm(in: browser, using: fixture.actions)
            #expect(browser.deletion == nil)
            #expect(try await fixture.actions.listJobs(activeOnly: false).map(\.kind) == [.permanentDelete])
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path) == ["C"])
            #expect(!FileManager.default.fileExists(atPath: fixture.context.dataDirectory.appending(path: "Studio/A").path))
        }
    }

    @Test func invalidFilterBlocksPreviouslyConfirmedSelection() async throws {
        try await withFixture { fixture in
            let confirmation = try await fixture.open(0)
            let browser = fixture.browser
            browser.filterOptions.syntax = .regex
            browser.updateFilter("[")
            #expect(!confirmation.matches(in: browser))
            await browser.loadPending()
            try #require(browser.filterError != nil)
            #expect(browser.selectedItems.map(\.name) == ["A"])
            await confirmation.confirm(in: browser, using: fixture.actions)
            #expect(confirmation.phase == .failed)
            confirmation.cancel(in: browser)
            #expect(!DeleteConfirmation.isAvailable(in: browser))
        }
    }

    @Test func cancelledOrChangedSelectionCannotSubmit() async throws {
        try await withFixture { fixture in
            let browser = fixture.browser
            #expect(!DeleteConfirmation.isAvailable(in: browser))
            let cancelled = try await fixture.open(1)
            #expect(!cancelled.canConfirm)
            await cancelled.confirm(in: browser, using: fixture.actions)
            cancelled.includePermanent = true
            #expect(cancelled.canConfirm)
            cancelled.cancel(in: browser)
            let changed = try await fixture.open(1)
            await cancelled.confirm(in: browser, using: fixture.actions)
            changed.includePermanent = true
            browser.select([fixture.directory.items[2].id])
            await changed.confirm(in: browser, using: fixture.actions)
            #expect(changed.message?.contains("已更改") == true)
            changed.cancel(in: browser)

            let stale = try await fixture.open(0)
            fixture.directory.items[0].resource?.capabilities.restore = false
            browser.retryLoad()
            await browser.loadPending()
            await stale.confirm(in: browser, using: fixture.actions)
            #expect(stale.phase == .failed)
            stale.cancel(in: browser)
            fixture.directory.items[0].resource?.capabilities.delete = false
            browser.retryLoad()
            await browser.loadPending()
            #expect(!DeleteConfirmation.isAvailable(in: browser))
            #expect(try await fixture.actions.listJobs(activeOnly: false).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func failedTrashOrNewSelectionStopsSecondGroup(fail: Bool) async throws {
        try await withFixture { fixture in
            let deletion = try await fixture.open(0, 1)
            deletion.includePermanent = true
            if fail { try FileManager.default.removeItem(at: fixture.root.appending(path: "A")) }
            let token = NotificationCenter.default.addObserver(forName: .folioJobSubmitted, object: nil, queue: nil) { note in
                guard (note.object as? FolioJobSnapshot)?.summary.kind == .trash else { return }
                MainActor.assumeIsolated { fixture.browser.select([fixture.directory.items[2].id]) }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            await deletion.confirm(in: fixture.browser, using: fixture.actions)
            #expect(deletion.phase == .failed)
            #expect(deletion.message != nil)
            #expect(try await fixture.actions.listJobs(activeOnly: false).allSatisfy { $0.kind == .trash })
            #expect(try Data(contentsOf: fixture.root.appending(path: "B")) == Data("B".utf8))
        }
    }

    @Test func replacedFileCannotUseOriginalConfirmationBeforeDirectoryEvent() async throws {
        try await withFixture { fixture in
            let deletion = try await fixture.open(1)
            let original = fixture.root.appending(path: "B")
            let moved = fixture.root.appending(path: "Previous")
            try FileManager.default.moveItem(at: original, to: moved)
            try Data("replacement".utf8).write(to: original)
            deletion.includePermanent = true
            await deletion.confirm(in: fixture.browser, using: fixture.actions)
            #expect(deletion.phase == .failed)
            #expect(deletion.message != nil)
            #expect(try Data(contentsOf: original) == Data("replacement".utf8))
            #expect(try Data(contentsOf: moved) == Data("B".utf8))
        }
    }

    @Test func sameSizeRewriteInvalidatesPermanentConfirmation() async throws {
        try await withFixture { fixture in
            let deletion = try await fixture.open(1)
            let file = fixture.root.appending(path: "B")
            let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try Data("X".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: try #require(date)], ofItemAtPath: file.path)
            deletion.includePermanent = true
            await deletion.confirm(in: fixture.browser, using: fixture.actions)
            #expect(deletion.phase == .failed)
            #expect(try Data(contentsOf: file) == Data("X".utf8))
        }
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "d\(UUID().uuidString.prefix(8))")
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: false)
        for name in ["A", "B", "C"] { try Data(name.utf8).write(to: initial.appending(path: name)) }
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let source = LocalDirectorySource(context: context)
        let directory = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
        try #require(directory.location.fileLocation?.address.local.path == Data(initial.path.utf8))
        try #require(directory.items.map(\.name) == ["A", "B", "C"])
        let fixture = Fixture(directory: directory, root: initial, context: context)
        await fixture.browser.loadPending()
        try await body(fixture)
    }
}
