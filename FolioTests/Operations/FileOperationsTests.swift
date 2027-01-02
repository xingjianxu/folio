import Foundation
import SQLite3
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FileOperationsTests {
    @Test func damagedJournalDoesNotPreventQuittingBeforeAnyWork() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let context = FolioContext(dataDirectory: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "operations.sqlite3")
        let broken = Data("not a database".utf8)
        try broken.write(to: url)
        await #expect(throws: ActionFailure.self) { try await context.operations.listJobs() }
        #expect(!context.operations.hasActiveJobs)
        try await context.operations.prepareToQuit()
        #expect(try Data(contentsOf: url) == broken)
    }

    @Test func blockedCheckpointPreventsQuitAndKeepsActionsAvailable() async throws {
        try await withFiles { source, directory, root in
            let actions = source.actions
            let job = try await actions.submit(.createFile(name: "source.txt", in: directory.location))
            let waiting = try await actions.watch(job.summary) { $0.summary.state != .waiting }
            let conflict = try #require(waiting.conflicts.first?.conflict)
            let url = source.context.dataDirectory.appending(path: "operations.sqlite3")
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
            try #require(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
            await #expect(throws: ActionFailure.self) { try await actions.prepareToQuit() }
            #expect(actions.hasActiveJobs)
            try #require(sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
            let skipped = try await actions.resolve(conflict, in: waiting.summary, decision: .skip)
            try await actions.watch(skipped.summary)
            let next = try await actions.submit(.createFile(name: "next.txt", in: directory.location))
            try await actions.watch(next.summary)
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "next.txt").path))
            try await actions.prepareToQuit()
        }
    }

    @Test func windowsShareCopyAndPersistentHistory() async throws {
        try await withFiles { source, directory, root in
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let folder = try #require(directory.items.first { $0.name == "out" }?.destination)
            let other = LocalDirectorySource(context: source.context)
            #expect(other.actions === source.actions)
            let accepted = try await source.actions.submit(.copy([file], to: folder))
            let done = try await other.actions.watch(accepted.summary)
            #expect(done.summary.state == .succeeded)
            #expect(try Data(contentsOf: root.appending(path: "out/source.txt")) == Data("new".utf8))
            try await source.actions.prepareToQuit()
            let next = FolioContext(dataDirectory: source.context.dataDirectory, initialDirectory: root)
            #expect(try await next.operations.history().first?.job == done)
        }
    }

    @Test func batchCopyPublishesAllTargetsAndClearsThemOnCancel() async throws {
        try await withFiles { source, directory, root in
            let first = try #require(directory.items.first { $0.name == "source.txt" })
            let folder = try #require(directory.items.first { $0.name == "out" }?.destination)
            let secondURL = root.appending(path: "second.txt")
            try Data("second".utf8).write(to: secondURL)
            let resource = try LocalFiles.resource(at: secondURL, source: source.context.source)
            let second = LocalDirectorySource.item(.with { $0.resource = resource })
            let queue = try await source.actions.queue()
            _ = try await source.actions.queue(.with {
                $0.instanceID = queue.instanceID
                $0.version = queue.version
                $0.edit = .manual(true)
            })
            let submitted = try await source.actions.submit(.copy([first, second], to: folder))
            let rows = try #require(submitted.copyTargets)
            #expect(rows.map(\.name) == ["source.txt", "second.txt"])
            #expect(rows.allSatisfy { $0.status == .waiting })
            #expect(rows.allSatisfy { LocalFiles.path(of: $0.url.deletingLastPathComponent()) == folder.fileLocation?.address.local.path })

            let cancelled = try await source.actions.control(.cancel, in: submitted)
            #expect(cancelled.summary.state == .cancelled)
            #expect(cancelled.copyTargets == nil)
            #expect(rows.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) })
        }
    }

    @Test func copyFailurePlaceholderSurvivesRefreshAndExpiresWhenLeavingDirectory() async throws {
        try await withFiles { source, directory, root in
            let input = try #require(directory.items.first { $0.name == "source.txt" })
            let destination = try #require(directory.items.first { $0.name == "out" }?.destination)
            let folder = try #require(destination.fileLocation)
            let entered = Date.now
            let queue = try await source.actions.queue()
            let paused = try await source.actions.queue(.with {
                $0.instanceID = queue.instanceID
                $0.version = queue.version
                $0.edit = .manual(true)
            })
            let submitted = try await source.actions.submit(.copy([input], to: destination))
            try FileManager.default.removeItem(at: root.appending(path: "source.txt"))
            let current = try await source.actions.queue()
            _ = try await source.actions.queue(.with {
                $0.instanceID = paused.instanceID
                $0.version = current.version
                $0.edit = .manual(false)
            })
            let job = try await source.actions.watch(submitted.summary)
            #expect(job.summary.state == .failed)
            let failure = try #require(job.copyTargets?.first)
            guard case .failed(let date, let reason) = failure.status else {
                Issue.record("预期取得复制失败的占位")
                return
            }
            #expect(!reason.isEmpty)
            #expect(failure.name == "source.txt")

            var visit = CopyPlaceholderVisit()
            #expect(visit.rows(in: folder, enteredAt: entered, jobs: [job]) == [failure])
            #expect(visit.rows(in: folder, enteredAt: entered, jobs: []) == [failure])
            #expect(visit.rows(in: directory.location.fileLocation,
                               enteredAt: date.addingTimeInterval(1), jobs: [job]).isEmpty)
            #expect(visit.rows(in: folder, enteredAt: date.addingTimeInterval(2), jobs: [job]).isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func conflictRemainsObservableUntilDecision(keepBoth: Bool) async throws {
        try await withFiles { source, directory, root in
            let actions = source.actions
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let target = try #require(directory.items.first { $0.name == "out" }?.destination)
            let existing = root.appending(path: "out/source.txt")
            try Data("old".utf8).write(to: existing)
            let job = try await actions.submit(.copy([file], to: target))
            var decisionRevision: UInt64?
            let done = try await actions.watch(job.summary) { current in
                if current.summary.state == .waiting {
                    #expect(current.isTracking)
                    #expect(try await actions.listJobs() == [current.summary])
                    let conflict = try #require(current.conflicts.first?.conflict)
                    let response = try await actions.resolve(conflict, in: current.summary,
                                                             decision: keepBoth ? .keepBoth : .skip)
                    decisionRevision = response.summary.revision
                    await #expect(throws: ActionFailure.self) {
                        try await actions.resolve(conflict, in: current.summary, decision: .skip)
                    }
                }
                return true
            }
            let revision = try #require(decisionRevision)
            #expect(done.summary.revision > revision)
            #expect(done.summary.state == (keepBoth ? .succeeded : .partial))
            #expect(done.items.first?.state == (keepBoth ? .completed : .skipped))
            #expect(!done.isTracking)
            #expect(try await actions.listJobs().isEmpty)
            #expect(try Data(contentsOf: existing) == Data("old".utf8))
            if keepBoth { #expect(try Data(contentsOf: root.appending(path: "out/source 2.txt")) == Data("new".utf8)) }
        }
    }

    @Test func reopenedPaneCanDiscoverAndResumeAWaitingJob() async throws {
        try await withFiles { source, directory, _ in
            let accepted = try await source.actions.submit(.createFile(name: "source.txt", in: directory.location))
            let waiting = try await source.actions.watch(accepted.summary) { $0.summary.state != .waiting }
            try #require(waiting.summary.state == .waiting)
            let reopened = LocalDirectorySource(context: source.context).actions
            let jobs = try await reopened.listJobs()
            try #require(jobs == [waiting.summary])
            let snapshot = try await reopened.job(waiting.summary)
            let conflict = try #require(snapshot.conflicts.first?.conflict)
            let running = try await reopened.resolve(conflict, in: snapshot.summary, decision: .skip)
            let done = try await reopened.watch(running.summary)
            #expect(done.items.first?.state == .skipped)
            #expect(try await reopened.listJobs().isEmpty)
        }
    }

    @Test func clipboardConflictCannotCreateAnEmptyFileAfterQuit() async throws {
        try await withFiles { source, directory, root in
            let actions = source.actions
            let content = Data("in memory only".utf8)
            let job = try await actions.submit(.createFile(name: "source.txt", in: directory.location, content: content))
            let waiting = try await actions.watch(job.summary) { $0.summary.state != .waiting }
            let conflict = try #require(waiting.conflicts.first?.conflict)
            try await actions.prepareToQuit()
            let journal = try OperationJournal(directory: source.context.dataDirectory)
            let previous = try #require(try journal.jobs().first)
            #expect(!previous.action.hasInitialContent)
            let next = FolioContext(dataDirectory: source.context.dataDirectory, initialDirectory: root)
            let interrupted = try await next.operations.job(waiting.summary)
            #expect(interrupted.summary.state == .interrupted)
            #expect(interrupted.controls == [.cancel])
            await #expect(throws: ActionFailure.self) {
                try await next.operations.resolve(conflict, in: waiting.summary, decision: .keepBoth)
            }
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "source 2.txt").path))
            #expect(try Data(contentsOf: root.appending(path: "source.txt")) == Data("new".utf8))
        }
    }

    @Test(arguments: [true, false])
    func expiredBackupIsRemovedOnlyIfUnchanged(replaced: Bool) async throws {
        try await withFiles { source, directory, root in
            let location = try #require(directory.location.fileLocation)
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let actions = source.actions
            _ = try await actions.historyPolicy(location, days: 7)
            let pending = try await actions.preparePermanentDelete([file])
            let accepted = try await actions.confirmPermanentDelete(pending, selection: [file])
            try await actions.watch(accepted.summary)
            try await actions.prepareToQuit()
            let data = source.context.dataDirectory
            let journal = try OperationJournal(directory: data)
            var job = try #require(try journal.jobs().first)
            let backup = try #require(job.safety[0]?.contents)
            job.safety[0]?.expires = 1
            try journal.save(job)
            if replaced { try Data("external".utf8).write(to: backup, options: .atomic) }
            let next = FolioContext(dataDirectory: data, initialDirectory: root)
            #expect(try await next.operations.history().count == 1)
            #expect(FileManager.default.fileExists(atPath: backup.path) == replaced)
            if replaced { #expect(try Data(contentsOf: backup) == Data("external".utf8)) }
        }
    }

    @Test func explicitDeleteIsBoundToTheSameSelectionAndUsedOnce() async throws {
        try await withFiles { source, directory, root in
            let actions = source.actions
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            var unreviewed = FileActionPlan()
            unreviewed.requestID = UUID().uuidString
            unreviewed.instanceID = source.context.instanceID
            unreviewed.sources = try [file.actionSource()]
            unreviewed.kind = .permanentDelete
            #expect(throws: InvalidAction.kind) { try unreviewed.validate() }
            let other = try #require(directory.items.first { $0.name == "out" })
            let cancelled = try await actions.preparePermanentDelete([file])
            cancelled.cancel()
            await #expect(throws: ActionFailure.self) {
                try await actions.confirmPermanentDelete(cancelled, selection: [file])
            }
            let changed = try await actions.preparePermanentDelete([file])
            await #expect(throws: ActionFailure.self) {
                try await actions.confirmPermanentDelete(changed, selection: [other])
            }
            let pending = try await actions.preparePermanentDelete([file])
            #expect(try await actions.listJobs(activeOnly: false).isEmpty)
            #expect(try Data(contentsOf: root.appending(path: "source.txt")) == Data("new".utf8))
            let job = try await actions.confirmPermanentDelete(pending, selection: [file])
            let done = try await actions.watch(job.summary)
            #expect(done.summary.state == .succeeded)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "source.txt").path))
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "out").path))
            await #expect(throws: ActionFailure.self) {
                try await actions.confirmPermanentDelete(pending, selection: [file])
            }
            #expect(try await actions.listJobs(activeOnly: false) == [done.summary])
        }
    }

    @Test func invalidDestinationStaleSourceAndUnavailableTrashNeverCreateJobs() async throws {
        try await withFiles { source, directory, root in
            var file = try #require(directory.items.first { $0.name == "source.txt" })
            var foreign = try #require(directory.location.fileLocation)
            foreign.source.instanceID = "other"
            file.resource?.capabilities.restore = false
            let invalid: [FileAction] = [
                .copy([file], to: BrowserLocation(foreign)),
                .move([file], to: BrowserLocation(id: "sample")),
                .createDirectory(name: "../escape", in: directory.location)
            ]
            for intent in invalid {
                await #expect(throws: ActionFailure.self) { try await source.actions.submit(intent) }
            }
            // Only prepare trash actions. Never use the host's trash in a test.
            let instanceID = try #require(directory.resource).id.source.instanceID
            #expect(throws: ActionFailure.self) { try FileAction.trash([file]).request(in: instanceID) }
            file.resource?.capabilities.restore = true
            file.resource?.capabilities.delete = false
            #expect(throws: ActionFailure.self) { try FileAction.trash([file]).request(in: instanceID) }
            file.resource?.capabilities.delete = true
            let trash = try FileAction.trash([file]).request(in: instanceID)
            #expect(trash.kind == .trash && trash.sources.count == 1)
            #expect(trash.sources.first?.address == file.resource?.address)
            let path = root.appending(path: "source.txt")
            try FileManager.default.moveItem(at: path, to: root.appending(path: "before"))
            try Data("replaced".utf8).write(to: path)
            do {
                _ = try await source.actions.submit(.rename(file, to: "renamed"))
                Issue.record("Stale source accepted")
            } catch let ActionFailure.rejected(reason) {
                #expect(reason.contains("已更改"))
            }
            #expect(try await source.actions.listJobs(activeOnly: false).isEmpty)
            #expect(try Data(contentsOf: path) == Data("replaced".utf8))
        }
    }

    @Test func symlinkRetainsOriginalAndNeverOverwritesAnExistingEntry() async throws {
        try await withFiles { source, directory, root in
            let original = try #require(directory.items.first { $0.name == "source.txt" })
            let target = try #require(directory.items.first { $0.name == "out" }?.resource)
            try #require(target.capabilities.createSymlink)
            let action = FileAction.createSymlink([original], to: target.transferLocation)
            let accepted = try await source.actions.submit(action)
            let result = try await source.actions.watch(accepted.summary)
            #expect(result.summary.kind == .createSymlink)
            #expect(result.summary.state == .succeeded && result.items.first?.output.address.local.kind == .symlink)
            let link = root.appending(path: "out/source.txt")
            let input = root.appending(path: "source.txt")
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == input.path)
            #expect(try Data(contentsOf: link) == Data("new".utf8))
            try FileManager.default.removeItem(at: link)
            try Data("existing".utf8).write(to: link)
            let collision = try await source.actions.submit(action)
            let failure = try await source.actions.watch(collision.summary) { $0.summary.state != .waiting }
            #expect(failure.summary.state == .failed && failure.itemFailures.count == 1)
            #expect(failure.conflicts.isEmpty)
            #expect(try Data(contentsOf: link) == Data("existing".utf8))
            #expect(try Data(contentsOf: input) == Data("new".utf8))
        }
    }

    @Test func createRenameMoveAndItemFailure() async throws {
        try await withFiles { source, directory, root in
            let actions = source.actions
            func run(_ intent: FileAction) async throws -> FolioJobSnapshot {
                let accepted = try await actions.submit(intent)
                return try await actions.watch(accepted.summary) { $0.summary.state != .waiting }
            }
            let created = try await run(.createDirectory(name: "folder", in: directory.location))
            let output = try #require(created.items.first?.output)
            var entry = FolioDirectoryEntry()
            entry.resource = output
            let renamed = try await run(.rename(LocalDirectorySource.item(entry), to: "renamed"))
            #expect(renamed.items.first?.output.displayName == "renamed")
            #expect(renamed.items.first?.output.id == output.id)
            entry.resource = try #require(renamed.items.first?.output)
            let target = try #require(directory.items.first { $0.name == "out" }?.destination)
            let moved = try await run(.move([LocalDirectorySource.item(entry)], to: target))
            #expect(moved.summary.state == .succeeded)
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "out/renamed").path))
            let failed = try await run(.createFile(name: String(repeating: "x", count: 1024), in: directory.location))
            #expect(failed.summary.state == .failed)
            #expect(failed.itemFailures.count == 1)
            #expect(failed.itemFailures.first?.failure.isEmpty == false)
        }
    }

    private func withFiles(_ check: (LocalDirectorySource, BrowserDirectory, URL) async throws -> Void) async throws {
        let files = FileManager.default
        // Permit testing rename and move on a dedicated, disposable test volume.
        let base = ProcessInfo.processInfo.environment["FOLIO_TEST_FILES_DIR"].map { URL(filePath: $0) }
            ?? files.temporaryDirectory
        let root = base.appending(path: "a\(UUID().uuidString.prefix(8))")
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial.appending(path: "out"), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: initial.appending(path: "source.txt"))
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let source = LocalDirectorySource(context: context)
        let directory = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
        try #require(directory.location.fileLocation?.address.local.path == Data(initial.path.utf8))
        try await check(source, directory, initial)
    }
}

extension FileOperationsTests {
    @Test func historyFiltersBothNamesAndRefusesAChangedOutputAfterConfirmation() async throws {
        try await withFiles { source, directory, root in
            let original = try #require(directory.items.first { $0.name == "source.txt" })
            let renamed = try await source.actions.submit(.rename(original, to: "renamed.txt"))
            let result = try await source.actions.watch(renamed.summary)
            let menu = CommandPresentation()
            await menu.refreshUndo(on: source)
            let choice = try #require(menu.latestUndo)
            let record = choice.record
            #expect(record.job == result)
            #expect(record.hasFinishedUnixMillis)
            #expect(record.matchingItems("SOURCE", file: original.resource?.id) != nil)
            #expect(record.matchingItems("renamed", file: nil) != nil)
            #expect(record.matchingItems("重命名", file: nil) != nil)
            #expect(record.matchingItems(record.time, file: nil) != nil)
            let folder = try #require(directory.items.first { $0.name == "out" }?.resource)
            #expect(record.matchingItems("renamed", file: folder.id) == nil)
            #expect(record.matchingItems("nonexistent", file: nil) == nil)

            let history = OperationHistory(localFiles: source, selected: original.resource, undo: choice)
            await history.refresh()
            let pending = try #require(history.confirmation)
            let output = root.appending(path: "renamed.txt")
            try Data("more data".utf8).write(to: output)
            await history.confirm(pending)
            #expect(history.failure != nil)
            #expect(history.confirmation == nil)
            #expect(try Data(contentsOf: output) == Data("more data".utf8))
            #expect(try await source.actions.history() == [record])
            let checks = try await source.actions.historyChecks(record)
            #expect(checks.map(\.reason) == [.changed])
            await menu.refreshUndo(on: source)
            #expect(menu.latestUndo == nil)
        }
    }

    @Test func historyKeepsOlderMoveAndDoesNotRetargetAnOutdatedMenu() async throws {
        try await withFiles { source, directory, root in
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let folder = try #require(directory.items.first { $0.name == "out" }?.destination)
            let moved = try await source.actions.submit(.move([file], to: folder))
            try await source.actions.watch(moved.summary)
            let menu = CommandPresentation()
            await menu.refreshUndo(on: source)
            let choice = try #require(menu.latestUndo)
            for value in 1...11 {
                let create = try await source.actions.submit(.createFile(name: "file-\(value)", in: folder))
                try await source.actions.watch(create.summary)
            }
            let history = OperationHistory(localFiles: source, selected: nil, undo: choice)
            await history.refresh()
            #expect(history.records.count == 12)
            #expect(history.failure != nil)
            #expect(history.confirmation == nil)
            await menu.refreshUndo(on: source)
            #expect(menu.latestUndo == nil)
            let last = try #require(history.records.last)
            #expect(last == choice.record)
            let undo = try await UndoChoice.check(last, using: source.actions)
            await history.confirm(undo)
            #expect(history.failure == nil)
            #expect(history.records.count == 13)
            #expect(history.status == "撤销 · 已完成")
            #expect(try Data(contentsOf: root.appending(path: "source.txt")) == Data("new".utf8))
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "out/source.txt").path))
        }
    }
}

extension FileOperationsTests {
    @Test func flatScanPreservesBothAddressesAndStopsOnDemand() async throws {
        try await withFiles { source, directory, root in
            let file = root.appending(path: "source.txt")
            let nested = root.appending(path: "out/source.txt")
            var request = FlatDirectoryQuery()
            request.location = try #require(directory.location.fileLocation)
            request.mode = .emptyDirectories
            var empty: [String] = []
            try await source.listFlat(request) { batch in
                #expect(batch.failures.isEmpty)
                empty += batch.entries.map(\.fileName)
                return true
            }
            #expect(empty == ["out"])
            try Data("other".utf8).write(to: nested)
            request.mode = .files
            request.fileExtensions = ["TXT"]
            var entries: [FolioResource] = []
            try await source.listFlat(request) { batch in
                #expect(batch.failures.isEmpty)
                entries += batch.entries
                return true
            }
            #expect(Set(entries.map(\.address.local.path)) == [Data(file.path.utf8), Data(nested.path.utf8)])
            #expect(Set(entries.map(\.id.objectID)).count == 2)
            #expect(entries.contains { $0.id == directory.items.first { $0.name == "source.txt" }?.resource?.id })

            // Exercise the stop callback with more than one 128-entry batch.
            let additionalFiles = 160
            for index in 0..<additionalFiles {
                try Data().write(to: root.appending(path: "out/\(index).txt"))
            }
            var count = 0
            try await source.listFlat(request) { batch in
                count += batch.entries.count
                return false
            }
            #expect(count > 0 && count < additionalFiles + entries.count)
            request.maxDepth = 1
            var shallow: [FolioResource] = []
            try await source.listFlat(request) { batch in
                shallow += batch.entries
                return true
            }
            #expect(shallow.map(\.address.local.path) == [Data(file.path.utf8)])
            request.location.source.instanceID += "-foreign"
            do {
                try await source.listFlat(request) { _ in Issue.record("Unexpected result"); return false }
                Issue.record("Foreign source should be rejected")
            } catch let failure as DirectoryFailure {
                #expect(failure.code == .accessDenied)
            }
        }
    }
}

extension FileOperationsTests {
    @Test func directorySizeSeparatesDeferredFromEmpty() async throws {
        try await withFiles { source, directory, root in
            var request = DirectorySizeQuery()
            request.location = try #require(directory.location.fileLocation)
            request.policy = .manual
            #expect(try await source.measureDirectory(request) == nil)
            request.refresh = true
            let initial = try await source.measureDirectory(request)
            #expect(initial?.logicalBytes == 3 && initial?.fileCount == 1 && initial?.directoryCount == 1)
            request.policy = .automatic
            request.refresh = false
            let child = root.appending(path: "out/new.txt")
            try Data("hello".utf8).write(to: child)
            let updated = try await source.measureDirectory(request)
            #expect(updated?.logicalBytes == 8 && updated?.fileCount == 2)
            try FileManager.default.removeItem(at: child)
            request.location.address = try #require(directory.items.first { $0.name == "out" }?.resource?.address)
            #expect(try await source.measureDirectory(request) == FolioDirectorySize())
            request.location.source.instanceID = "another-localFiles"
            do {
                _ = try await source.measureDirectory(request)
                Issue.record("Foreign source accepted")
            } catch let failure as DirectoryFailure {
                #expect(failure.code == .accessDenied)
            }
        }
    }
}

extension FileOperationsTests {
    @Test func twoChangesUndoAndRedoInOrderAcrossRefresh() async throws {
        try await withFiles { source, directory, root in
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let folder = try #require(directory.items.first { $0.name == "out" }?.destination)
            let actions = source.actions
            let rename = try await actions.submit(.rename(file, to: "second.txt"))
            try await actions.watch(rename.summary)
            let current = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            let renamed = try #require(current.items.first { $0.name == "second.txt" })
            let move = try await actions.submit(.move([renamed], to: folder))
            try await actions.watch(move.summary)
            let history = OperationHistory(localFiles: source, selected: file.resource)
            await history.refresh()
            let original = try #require(history.records.last)
            let moved = try #require(history.records.first)
            await #expect(throws: ActionFailure.self) { try await UndoChoice.check(original, using: actions) }
            await history.confirm(try await UndoChoice.check(moved, using: actions))
            let backMove = try #require(history.records.first)
            #expect(backMove.offersRedo)
            #expect(try Data(contentsOf: root.appending(path: "second.txt")) == Data("new".utf8))
            await history.confirm(try await UndoChoice.check(original, using: actions))
            #expect(try Data(contentsOf: root.appending(path: "source.txt")) == Data("new".utf8))
            await history.refresh()
            let backRename = try #require(history.records.first)
            await #expect(throws: ActionFailure.self) { try await UndoChoice.check(backMove, using: actions) }
            await history.confirm(try await UndoChoice.check(backRename, using: actions))
            #expect(try Data(contentsOf: root.appending(path: "second.txt")) == Data("new".utf8))
            await history.confirm(try await UndoChoice.check(backMove, using: actions))
            #expect(history.failure == nil)
            #expect(history.status == "重做 · 已完成")
            #expect(history.records.count == 6)
            #expect(history.records[0].matchingItems("重做", file: file.resource?.id) != nil)
            #expect(try Data(contentsOf: root.appending(path: "out/second.txt")) == Data("new".utf8))
        }
    }

    @Test func selectedBatchSkipsOnlyLateExternalEditAndPreservesUnselectedFile() async throws {
        try await withFiles { source, directory, root in
            let names = ["first.txt", "second.txt", "third.txt"]
            for name in names { try Data(name.utf8).write(to: root.appending(path: name)) }
            let current = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            let files = current.items.filter { names.contains($0.name) }
            try #require(files.count == 3)
            let folder = try #require(directory.items.first { $0.name == "out" }?.destination)
            let actions = source.actions
            let move = try await actions.submit(.move(files, to: folder))
            try await actions.watch(move.summary)
            let history = OperationHistory(localFiles: source, selected: nil)
            await history.refresh()
            let record = try #require(history.records.first)
            #expect(record.matchingItems("out/second", file: nil)?.map(\.index) == [1])
            #expect(record.matchingItems("移动", file: files[0].resource?.id)?.map(\.index) == [0])
            let checks = try await actions.historyChecks(record)
            let choice = try #require(UndoChoice.make(record, items: Array(record.job.items.prefix(2)), checks: checks))
            let changed = root.appending(path: "out/first.txt")
            try Data("external".utf8).write(to: changed)
            await history.confirm(choice)
            #expect(history.failure != nil)
            #expect(history.status == "撤销 · 已完成 1/2")
            #expect(try Data(contentsOf: changed) == Data("external".utf8))
            #expect(try Data(contentsOf: root.appending(path: "second.txt")) == Data("second.txt".utf8))
            #expect(try Data(contentsOf: root.appending(path: "out/third.txt")) == Data("third.txt".utf8))
            let after = try await actions.historyChecks(record)
            #expect(after.map(\.reason) == [.changed, .alreadyReversed, .available])
            let redo = try #require(history.records.first)
            await history.confirm(try await UndoChoice.check(redo, using: actions))
            #expect(try Data(contentsOf: root.appending(path: "out/second.txt")) == Data("second.txt".utf8))
        }
    }

    @Test func safetyPolicyDefaultsToLightweightAndConfirmsOnlyCheckedItem() async throws {
        try await withFiles { source, directory, root in
            let actions = source.actions
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let folder = try #require(directory.items.first { $0.name == "out" }?.destination?.fileLocation)
            let location = try #require(directory.location.fileLocation)
            #expect(try await actions.historyPolicy(location).retentionMillis == 0)
            let policy = try await actions.historyPolicy(location, days: 7)
            #expect(policy.retentionMillis == 604_800_000)
            #expect(try await actions.historyPolicy(folder).inheritedFrom == policy.path)
            let pending = try await actions.preparePermanentDelete([file])
            let job = try await actions.confirmPermanentDelete(pending, selection: [file])
            try await actions.watch(job.summary)
            #expect(try await actions.historyPolicy(location, days: 0).retentionMillis == 0)
            let history = OperationHistory(localFiles: source, selected: nil, directory: location)
            await history.refresh()
            let record = try #require(history.records.first)
            let item = try #require(record.job.items.first)
            await history.checkSafety(record, item: item)
            let choice = try #require(history.safetyConfirmation)
            let path = root.appending(path: "source.txt")
            #expect(!FileManager.default.fileExists(atPath: path.path))
            try Data("external".utf8).write(to: path)
            await history.restore(choice)
            #expect(history.failure != nil)
            #expect(try Data(contentsOf: path) == Data("external".utf8))
            try FileManager.default.removeItem(at: path)
            await history.checkSafety(record, item: item)
            let checked = try #require(history.safetyConfirmation)
            await history.restore(checked)
            #expect(history.status == "旧内容已恢复")
            #expect(try Data(contentsOf: path) == Data("new".utf8))
        }
    }
}

extension FileOperationsTests {
    @Test func groupingKeepsTheCreatedFolderAndReversesOnlyItsMovedFile() async throws {
        try await withFiles { source, directory, root in
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let actions = source.actions
            let group = try await actions.submit(.moveToNewDirectory([file], name: "Group", in: directory.location))
            try await actions.watch(group.summary)
            let history = OperationHistory(localFiles: source, selected: nil)
            await history.refresh()
            let record = try #require(history.records.first)
            let checks = try await actions.historyChecks(record)
            #expect(checks.map(\.reason) == [.unsupported, .available])
            let choice = try #require(UndoChoice.make(record, items: Array(record.job.items.dropFirst()), checks: checks))
            await history.confirm(choice)
            #expect(try Data(contentsOf: root.appending(path: "source.txt")) == Data("new".utf8))
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Group").path).isEmpty)
        }
    }
}

extension FileOperationsTests {
    @Test func copyPreferencesOnlyApplyToFutureCopiesWithDistinctIdentities() async throws {
        try await withFiles { source, _, initial in
            let laterFolder = initial.appending(path: "later")
            try FileManager.default.createDirectory(at: laterFolder, withIntermediateDirectories: false)

            let directory = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            let metadata = source.context.information
            let file = try #require(directory.items.first { $0.name == "source.txt" })
            let original = try #require(file.resource)
            let firstTarget = try #require(directory.items.first { $0.name == "out" }?.destination)
            let laterTarget = try #require(directory.items.first { $0.name == "later" }?.destination)
            let originalID = try await metadata.change { @Sendable state in
                let id = state.identify(original)
                state.tags["test"] = "复制偏好夹具"
                state.files[id]?.tags.insert("test")
                return id
            }

            let model = CopyInheritanceSettingsModel(context: source.context, usesSamples: false)
            await model.reload()
            try #require(model.canEdit && model.settings?.policy.tags == true)
            let firstID = try await copyFixture(file, to: firstTarget, source: source, metadata: metadata)
            #expect(firstID != originalID)

            await model.update(.tags(false))
            let saved = try #require(model.settings?.policy)
            #expect(!saved.tags && saved.rating && saved.notes && saved.globalAttributes)
            let laterID = try await copyFixture(file, to: laterTarget, source: source, metadata: metadata)
            #expect(Set([originalID, firstID, laterID]).count == 3)
            let taggedIDs = await metadata.catalog.files.filter { $0.value.tags.contains("test") }.keys
            #expect(taggedIDs.sorted() == [originalID, firstID].sorted())
            await model.reload()
            #expect(model.settings?.policy == saved)
        }
    }

    private func copyFixture(
        _ file: BrowserItem, to target: BrowserLocation, source: LocalDirectorySource,
        metadata: FileInformation
    ) async throws -> String {
        let accepted = try await source.actions.submit(.copy([file], to: target))
        let done = try await source.actions.watch(accepted.summary)
        try #require(done.summary.state == .succeeded)
        let output = try await source.list(DirectoryQuery(location: target, ascending: true, text: "", locate: false))
        let resource = try #require(output.items.first { $0.name == file.name }?.resource)
        let catalog = await metadata.catalog
        return try #require(catalog.files.first { $0.value.resource.id == resource.id }?.key)
    }
}

extension FileOperationsTests {
    @Test func deletingDirectoryChecksAllChildrenAndDoesNotFollowLinks() async throws {
        try await withFiles { source, directory, root in
            let folder = try #require(directory.items.first { $0.name == "out" })
            let child = root.appending(path: "out/data")
            let original = root.appending(path: "source.txt")
            try Data("old".utf8).write(to: child)
            try FileManager.default.createSymbolicLink(at: root.appending(path: "out/link"), withDestinationURL: original)
            let previous = try await source.actions.preparePermanentDelete([folder])
            try Data("new".utf8).write(to: child, options: .atomic)
            await #expect(throws: ActionFailure.self) {
                try await source.actions.confirmPermanentDelete(previous, selection: [folder])
            }
            #expect(try Data(contentsOf: child) == Data("new".utf8))
            let confirmed = try await source.actions.preparePermanentDelete([folder])
            let job = try await source.actions.confirmPermanentDelete(confirmed, selection: [folder])
            let done = try await source.actions.watch(job.summary)
            #expect(done.summary.state == .succeeded)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "out").path))
            #expect(try Data(contentsOf: original) == Data("new".utf8))
        }
    }

    @Test func stagingCleanupPreservesAReplacementDirectory() async throws {
        try await withFiles { _, _, root in
            let manager = FileManager.default
            let tmp = FileTransfer.staging(at: root.appending(path: "target"))
            try Data().write(to: tmp)
            let staged = try FileTransfer.StagingEntry(tmp)
            try manager.moveItem(at: tmp, to: root.appending(path: "moved"))
            try manager.createDirectory(at: tmp, withIntermediateDirectories: false)
            let other = tmp.appending(path: "unrelated")
            try Data("keep".utf8).write(to: other)
            staged.cleanUp()
            #expect(try Data(contentsOf: other) == Data("keep".utf8))
        }
    }

    @Test func mergedMoveOnlyRemovesEmptyReviewedDirectories() async throws {
        try await withFiles { source, _, root in
            let files = FileManager.default
            for path in ["Books", "out/Books"] {
                try files.createDirectory(at: root.appending(path: path), withIntermediateDirectories: false)
            }
            try Data("new".utf8).write(to: root.appending(path: "Books/chapter"))
            try Data("old".utf8).write(to: root.appending(path: "out/Books/cover"))
            let listing = try await source.list(.init(location: nil, ascending: true, text: "", locate: false))
            let input = try #require(listing.items.first { $0.name == "Books" })
            let destination = try #require(listing.items.first { $0.name == "out" }?.destination)
            let started = try await source.actions.submit(.move([input], to: destination))
            let waiting = try await source.actions.watch(started.summary) { $0.summary.state != .waiting }
            let conflict = try #require(waiting.conflicts.first?.conflict)
            var decision = FolioConflictDecision()
            decision.query = waiting.summary.conflictQuery(conflict)
            decision.choice = .mergeDirectories
            let resumed = try await source.actions.decide(decision, in: waiting.summary)
            let done = try await source.actions.watch(resumed.summary)
            #expect(done.summary.state == .succeeded)
            #expect(!files.fileExists(atPath: root.appending(path: "Books").path))
            #expect(try Data(contentsOf: root.appending(path: "out/Books/chapter")) == Data("new".utf8))
            #expect(try Data(contentsOf: root.appending(path: "out/Books/cover")) == Data("old".utf8))
        }
    }
}

extension FileOperationsTests {
    @Test(arguments: ["added", "replaced", "modified"])
    func crossVolumeCleanupRejectsChangesAfterVerification(_ change: String) async throws {
        try await withFiles { source, directory, root in
            let context = source.context
            let scheduler = try FileScheduler(source: context.source, directory: context.dataDirectory,
                                              archives: LocalArchives(source: context.source),
                                              information: context.information, active: .init(initialState: false))
            let files = FileManager.default
            let folder = try #require(directory.items.first { $0.name == "out" })
            let original = root.appending(path: "out")
            let destination = root.appending(path: "copy")
            let child = original.appending(path: "sub/child.txt")
            try files.createDirectory(at: original.appending(path: "sub"), withIntermediateDirectories: false)
            try Data("same".utf8).write(to: child)
            // Exercise both sides of the cross-volume source removal gate without
            // mounting a second disk or relying on the timing of an external writer.
            let review = try await scheduler.capture([folder.actionSource()], emptyTrash: false)
            try files.copyItem(at: original, to: destination)
            try FileScheduler.verifyTree(original, destination)
            let edited = change == "added" ? original.appending(path: "sub/new") : child
            try Data("edit".utf8).write(to: edited, options: change == "replaced" ? .atomic : [])
            await #expect(throws: (any Error).self) {
                try await scheduler.removeReviewed(original, review: review)
            }
            #expect(try Data(contentsOf: edited) == Data("edit".utf8))
            #expect(try Data(contentsOf: destination.appending(path: "sub/child.txt")) == Data("same".utf8))
        }
    }

    @Test(arguments: ["preflight", "swappedFile", "swappedDirectory"])
    func replacementProtectsConcurrentChanges(_ change: String) async throws {
        try await withFiles { _, _, root in
            let files = FileManager.default
            let target = root.appending(path: "source.txt")
            let work = FileTransfer.staging(at: target)
            try Data("incoming".utf8).write(to: work)
            let stage = try FileTransfer.StagingEntry(work)
            let previous = try LocalFiles.metadata(target)
            let incoming = try LocalFiles.metadata(work)
            try files.moveItem(at: target, to: root.appending(path: "original"))
            let edited: URL
            if change == "swappedDirectory" {
                try files.createDirectory(at: target, withIntermediateDirectories: false)
                edited = target.appending(path: "keep")
            } else { edited = target }
            try Data("keep".utf8).write(to: edited)
            if change == "preflight" {
                #expect(throws: ActionFailure.self) {
                    try FileTransfer.publish(work, to: target, replacing: LocalFiles.version(previous))
                }
            } else {
                // A different object appeared after the last stat and before RENAME_SWAP.
                #expect(throws: (any Error).self) {
                    try FileTransfer.exchange(work, with: target, incoming: incoming, previous: previous)
                }
            }
            stage.cleanUp()
            #expect(try Data(contentsOf: edited) == Data("keep".utf8))
            #expect(try Data(contentsOf: root.appending(path: "original")) == Data("new".utf8))
        }
    }

    @Test func stagingDescriptorDetectsExternalReplacementMidWrite() async throws {
        try await withFiles { _, _, root in
            let files = FileManager.default
            #expect(LocalFiles.supportsPersistentObjectIDs(at: root))

            let tmp = FileTransfer.staging(at: root.appending(path: "target.txt"))
            let fd = open(tmp.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            try #require(fd >= 0)
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var staged = try FileTransfer.StagingEntry(tmp, handle: handle)
            try handle.write(contentsOf: Data("payload".utf8))
            try handle.synchronize()
            _ = try staged.verifyAndRefresh()

            try files.moveItem(at: tmp, to: root.appending(path: "displaced.tmp"))
            try Data("external".utf8).write(to: tmp)
            #expect(throws: ActionFailure.self) { try staged.verifyAndRefresh() }
            #expect(throws: ActionFailure.self) { try staged.detach() }
            staged.cleanUp()
            #expect(try Data(contentsOf: tmp) == Data("external".utf8))

            let second = FileTransfer.staging(at: root.appending(path: "clean.txt"))
            let fd2 = open(second.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            try #require(fd2 >= 0)
            let handle2 = FileHandle(fileDescriptor: fd2, closeOnDealloc: true)
            var staged2 = try FileTransfer.StagingEntry(second, handle: handle2)
            try handle2.write(contentsOf: Data("cleanup".utf8))
            try handle2.synchronize()
            try staged2.detach()
            try handle2.close()
            staged2.cleanUp()
            #expect(!files.fileExists(atPath: second.path))

            // Replacing a hard link with another link to the same inode must either
            // unlink the source link (APFS RENAME_SWAP) or fail rather than silently no-op.
            let original = root.appending(path: "source.txt")
            let hardLink = root.appending(path: "hardlink.txt")
            try files.linkItem(at: original, to: hardLink)
            let linkStat = try LocalFiles.metadata(hardLink)
            let origStat = try LocalFiles.metadata(original)
            try FileTransfer.exchange(hardLink, with: original, incoming: linkStat, previous: origStat)
            #expect(!files.fileExists(atPath: hardLink.path))
            #expect(try Data(contentsOf: original) == Data("new".utf8))
        }
    }
}

extension FileOperationsTests {
    private func withExFATVolume(_ check: (URL) async throws -> Void) async throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appending(path: "folio-exfat-\(UUID().uuidString.prefix(8))")
        let mount = work.appending(path: "mnt")
        let image = work.appending(path: "volume.dmg")
        try files.createDirectory(at: mount, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer {
            let detach = Process()
            detach.executableURL = URL(filePath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", mount.path, "-force", "-quiet"]
            try? detach.run()
            detach.waitUntilExit()
            try? files.removeItem(at: work)
        }
        func runHDIUtil(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = arguments
            let stderr = Pipe()
            process.standardOutput = Pipe()
            process.standardError = stderr
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                throw ActionFailure.rejected("hdiutil 失败：\(message)")
            }
        }
        try runHDIUtil(["create", "-size", "16m", "-fs", "ExFAT", "-volname", "FolioExFAT", "-ov", image.path])
        try runHDIUtil(["attach", "-nobrowse", "-mountpoint", mount.path, image.path])
        #expect(!LocalFiles.supportsPersistentObjectIDs(at: mount))
        try await check(mount)
    }

    private func stagingFiles(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".folio-") }
    }

    @Test func copiesFilesAndDirectoriesToExFATVolume() async throws {
        try await withExFATVolume { volume in
            try await withFiles { source, _, root in
                let files = FileManager.default
                let payload = Data(repeating: 0x5A, count: 128 * 1024)
                let nonEmptyURL = root.appending(path: "payload.bin")
                try payload.write(to: nonEmptyURL)
                #expect(chmod(nonEmptyURL.path, 0o644) == 0)

                let emptyURL = root.appending(path: "empty.txt")
                try Data().write(to: emptyURL)

                let folderURL = root.appending(path: "bundle")
                try files.createDirectory(at: folderURL.appending(path: "nested"), withIntermediateDirectories: true)
                let nestedFile = folderURL.appending(path: "nested/note.txt")
                try Data("nested content".utf8).write(to: nestedFile)
                #expect(chmod(nestedFile.path, 0o644) == 0)

                let listing = try await source.list(.init(location: nil, ascending: true, text: "", locate: false))
                let targetDir = try LocalFiles.resource(at: volume, source: source.context.source).transferLocation
                let nonEmpty = try #require(listing.items.first { $0.name == "payload.bin" })
                let empty = try #require(listing.items.first { $0.name == "empty.txt" })
                let folder = try #require(listing.items.first { $0.name == "bundle" })

                let job = try await source.actions.submit(.copy([nonEmpty, empty, folder], to: targetDir))
                let done = try await source.actions.watch(job.summary)
                #expect(done.summary.state == .succeeded)
                #expect(done.items.count == 3)
                #expect(done.items[0].permissionsNotPreserved)
                #expect(done.items[2].permissionsNotPreserved)
                #expect(try Data(contentsOf: volume.appending(path: "payload.bin")) == payload)
                #expect(try Data(contentsOf: volume.appending(path: "empty.txt")).isEmpty)
                #expect(try Data(contentsOf: volume.appending(path: "bundle/nested/note.txt")) == Data("nested content".utf8))
                #expect(try stagingFiles(in: volume).isEmpty)

                // Verify StagingEntry cleans up after exFAT inode transition on failure,
                // while still refusing to delete an externally replaced file.
                let leak = FileTransfer.staging(at: volume.appending(path: "leak.txt"))
                let fd = open(leak.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                try #require(fd >= 0)
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                let beforeIno = try LocalFiles.metadata(leak).st_ino
                let staged = try FileTransfer.StagingEntry(leak, handle: handle)
                try handle.write(contentsOf: Data("exfat cluster".utf8))
                try handle.synchronize()
                let afterIno = try LocalFiles.metadata(leak).st_ino
                #expect(beforeIno != afterIno)
                staged.cleanUp()
                try handle.close()
                #expect(!files.fileExists(atPath: leak.path))

                let replaced = FileTransfer.staging(at: volume.appending(path: "replaced.txt"))
                let fd2 = open(replaced.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                try #require(fd2 >= 0)
                let handle2 = FileHandle(fileDescriptor: fd2, closeOnDealloc: true)
                defer { try? handle2.close() }
                var staged2 = try FileTransfer.StagingEntry(replaced, handle: handle2)
                try handle2.write(contentsOf: Data("first".utf8))
                try handle2.synchronize()
                try files.moveItem(at: replaced, to: volume.appending(path: "moved.tmp"))
                try Data("external-exfat".utf8).write(to: replaced)
                #expect(throws: ActionFailure.self) { try staged2.verifyAndRefresh() }
                staged2.cleanUp()
                #expect(try Data(contentsOf: replaced) == Data("external-exfat".utf8))
            }
        }
    }

    @Test func movesRenamesAndGroupsOnExFATVolume() async throws {
        try await withExFATVolume { volume in
            try await withFiles { source, directory, root in
                let files = FileManager.default
                let actions = source.actions
                let destFolder = volume.appending(path: "dest")
                try files.createDirectory(at: destFolder, withIntermediateDirectories: false)
                try Data("first".utf8).write(to: volume.appending(path: "alpha.txt"))
                try Data("old".utf8).write(to: destFolder.appending(path: "alpha.txt"))
                try Data().write(to: volume.appending(path: "zero.txt"))
                try Data("keep".utf8).write(to: volume.appending(path: "beta.txt"))
                try files.createDirectory(at: volume.appending(path: "sub"), withIntermediateDirectories: false)

                let volumeLoc = try LocalFiles.resource(at: volume, source: source.context.source).transferLocation
                let destLoc = try LocalFiles.resource(at: destFolder, source: source.context.source).transferLocation

                // 1. Same-volume move with replace conflict (exercises RENAME_SWAP fallback).
                let volList = try await source.list(.init(location: volumeLoc, ascending: true, text: "", locate: false))
                let alpha = try #require(volList.items.first { $0.name == "alpha.txt" })
                let moveReplace = try await actions.submit(.move([alpha], to: destLoc))
                let waiting = try await actions.watch(moveReplace.summary) { $0.summary.state != .waiting }
                let conflict = try #require(waiting.conflicts.first?.conflict)
                var replaceDecision = FolioConflictDecision()
                replaceDecision.query = waiting.summary.conflictQuery(conflict)
                replaceDecision.choice = .replace
                let replaced = try await actions.decide(replaceDecision, in: waiting.summary)
                let replacedDone = try await actions.watch(replaced.summary)
                #expect(replacedDone.summary.state == .succeeded)
                #expect(!files.fileExists(atPath: volume.appending(path: "alpha.txt").path))
                #expect(try Data(contentsOf: destFolder.appending(path: "alpha.txt")) == Data("first".utf8))

                // 2. Same-volume move of 0-byte file and normal + case-only renames (RENAME_EXCL fallback).
                let zero = try #require(volList.items.first { $0.name == "zero.txt" })
                let movedZero = try await actions.watch(try await actions.submit(.move([zero], to: destLoc)).summary)
                #expect(movedZero.summary.state == .succeeded)
                #expect(try Data(contentsOf: destFolder.appending(path: "zero.txt")).isEmpty)

                let beta = try #require(volList.items.first { $0.name == "beta.txt" })
                let renamedCase = try await actions.watch(try await actions.submit(.rename(beta, to: "BETA.TXT")).summary)
                #expect(renamedCase.summary.state == .succeeded)
                #expect(try files.contentsOfDirectory(atPath: volume.path).contains("BETA.TXT"))

                let sub = try #require(volList.items.first { $0.name == "sub" })
                let renamedDir = try await actions.watch(try await actions.submit(.rename(sub, to: "SUB")).summary)
                #expect(renamedDir.summary.state == .succeeded)
                #expect(try files.contentsOfDirectory(atPath: volume.path).contains("SUB"))

                // 3. Move multiple files into a newly created directory on exFAT.
                try Data("one".utf8).write(to: volume.appending(path: "one.txt"))
                try Data("two".utf8).write(to: volume.appending(path: "two.txt"))
                let volList2 = try await source.list(.init(location: volumeLoc, ascending: true, text: "", locate: false))
                let one = try #require(volList2.items.first { $0.name == "one.txt" })
                let two = try #require(volList2.items.first { $0.name == "two.txt" })
                let grouped = try await actions.watch(try await actions.submit(.moveToNewDirectory([one, two], name: "Batch", in: volumeLoc)).summary)
                #expect(grouped.summary.state == .succeeded)
                #expect(try Data(contentsOf: volume.appending(path: "Batch/one.txt")) == Data("one".utf8))
                #expect(try Data(contentsOf: volume.appending(path: "Batch/two.txt")) == Data("two".utf8))

                // 4. Cross-volume move APFS -> exFAT keeps source on permission mismatch per spec.
                let apfsFileURL = root.appending(path: "source.txt")
                #expect(chmod(apfsFileURL.path, 0o644) == 0)
                let apfsList = try await source.list(.init(location: nil, ascending: true, text: "", locate: false))
                let apfsFile = try #require(apfsList.items.first { $0.name == "source.txt" })
                let apfsToExfat = try await actions.watch(try await actions.submit(.move([apfsFile], to: volumeLoc)).summary)
                #expect(apfsToExfat.summary.state == .failed)
                #expect(apfsToExfat.itemFailures.first?.failure.contains("副本权限不一致") == true)
                #expect(try Data(contentsOf: volume.appending(path: "source.txt")) == Data("new".utf8))
                #expect(try Data(contentsOf: apfsFileURL) == Data("new".utf8))

                // 5. Cross-volume move exFAT -> APFS removes source cleanly after verification.
                let outDir = try #require(directory.items.first { $0.name == "out" }?.destination)
                let volList3 = try await source.list(.init(location: volumeLoc, ascending: true, text: "", locate: false))
                let batch = try #require(volList3.items.first { $0.name == "Batch" })
                let exfatToApfs = try await actions.watch(try await actions.submit(.move([batch], to: outDir)).summary)
                #expect(exfatToApfs.summary.state == .succeeded)
                #expect(!files.fileExists(atPath: volume.appending(path: "Batch").path))
                #expect(try Data(contentsOf: root.appending(path: "out/Batch/one.txt")) == Data("one".utf8))
                #expect(try stagingFiles(in: volume).isEmpty)
            }
        }
    }

    @Test func writesEditsRestoresAndResumesOnExFATVolume() async throws {
        try await withExFATVolume { volume in
            try await withFiles { source, _, root in
                let actions = source.actions
                let volumeResource = try LocalFiles.resource(at: volume, source: source.context.source)
                let volumeLoc = volumeResource.transferLocation

                // 1. Create empty & non-empty files on exFAT.
                let createdEmpty = try await actions.watch(try await actions.submit(.createFile(name: "blank.txt", in: volumeLoc)).summary)
                #expect(createdEmpty.summary.state == .succeeded)
                #expect(try Data(contentsOf: volume.appending(path: "blank.txt")).isEmpty)

                let created = try await actions.watch(try await actions.submit(.createFile(name: "doc.txt", in: volumeLoc, content: Data("v1".utf8))).summary)
                #expect(created.summary.state == .succeeded)
                #expect(try Data(contentsOf: volume.appending(path: "doc.txt")) == Data("v1".utf8))

                // 2. Enable safety history, save edit, then restore previous content on exFAT.
                _ = try await actions.historyPolicy(try #require(volumeLoc.fileLocation), days: 7)
                let docURL = volume.appending(path: "doc.txt")
                let docRes = try LocalFiles.resource(at: docURL, source: source.context.source)
                var header = FolioEditHeader()
                header.requestID = UUID().uuidString
                header.source = docRes.archiveSource
                header.expectedVersion = try FileTransfer.digest(docURL)
                header.sizeBytes = UInt64("v2-updated".utf8.count)
                let saved = try await actions.watch(try await actions.submitEdit(header, content: Data("v2-updated".utf8)).summary)
                #expect(saved.summary.state == .succeeded)
                #expect(try Data(contentsOf: docURL) == Data("v2-updated".utf8))

                try await actions.restoreSafety(saved.summary, index: 0)
                #expect(try Data(contentsOf: docURL) == Data("v1".utf8))
                #expect(try stagingFiles(in: volume).isEmpty)

                // 3. Interrupt and resume a copy to exFAT across a checkpoint.
                let bigURL = root.appending(path: "resume.bin")
                let bigData = Data((0..<(512 * 1024)).map { UInt8($0 & 0xFF) })
                try bigData.write(to: bigURL)
                let listing = try await source.list(.init(location: nil, ascending: true, text: "", locate: false))
                let bigItem = try #require(listing.items.first { $0.name == "resume.bin" })
                let queue = try await actions.queue()
                _ = try await actions.queue(.with {
                    $0.instanceID = queue.instanceID
                    $0.version = queue.version
                    $0.edit = .globalLimit(128 * 1024)
                })
                let started = try await actions.submit(.copy([bigItem], to: volumeLoc))
                let progressed = try await actions.watch(started.summary) { snapshot in
                    snapshot.summary.bytesDone == 0 && snapshot.isTracking
                }
                try #require(progressed.summary.bytesDone > 0)
                try await actions.prepareToQuit()

                let reopened = FolioContext(dataDirectory: source.context.dataDirectory, initialDirectory: root)
                let q2 = try await reopened.operations.queue()
                _ = try await reopened.operations.queue(.with {
                    $0.instanceID = q2.instanceID
                    $0.version = q2.version
                    $0.edit = .globalLimit(0)
                })
                let interrupted = try await reopened.operations.job(started.summary)
                #expect(interrupted.summary.state == .interrupted)
                let review = try await reopened.operations.recovery(interrupted.summary)
                let entry = try #require(review.entries.first)
                #expect(entry.state == .canResume)
                var decision = FolioRecoveryDecision()
                decision.query = review.query
                decision.entry = entry
                decision.choice = .resume
                let resumed = try await reopened.operations.decideRecovery(decision, in: interrupted.summary)
                let finished = try await reopened.operations.watch(resumed.summary)
                #expect(finished.summary.state == .succeeded)
                #expect(try Data(contentsOf: volume.appending(path: "resume.bin")) == bigData)
                #expect(try stagingFiles(in: volume).isEmpty)
            }
        }
    }

    @Test func archivesCreateExtractAndEditOnExFATVolume() async throws {
        try await withExFATVolume { volume in
            try await withFiles { source, directory, root in
                let actions = source.actions
                let volumeResource = try LocalFiles.resource(at: volume, source: source.context.source)
                let file = try #require(directory.items.first { $0.name == "source.txt" })

                // 1. Create a ZIP directly on exFAT.
                var create = FileActionPlan()
                create.instanceID = source.context.instanceID
                create.requestID = UUID().uuidString
                create.kind = .createArchive
                create.sources = [try file.actionSource()]
                create.destination = try #require(volumeResource.transferLocation.fileLocation)
                create.name = "pack.zip"
                create.archiveOptions.format = .zip
                let created = try await actions.watch(try await actions.archive(create, password: "").summary)
                #expect(created.summary.state == .succeeded)
                let zipURL = volume.appending(path: "pack.zip")
                #expect(FileManager.default.fileExists(atPath: zipURL.path))
                #expect(try stagingFiles(in: volume).isEmpty)

                // 2. Add another file into the exFAT ZIP (exercises ArchiveWriter StagingEntry + RENAME_SWAP fallback).
                let extraURL = root.appending(path: "extra.txt")
                try Data("extra".utf8).write(to: extraURL)
                let extraRes = try LocalFiles.resource(at: extraURL, source: source.context.source)
                let zipRes = try LocalFiles.resource(at: zipURL, source: source.context.source)
                let inspected = try await actions.inspectArchive(zipRes)
                var add = FileActionPlan()
                add.instanceID = source.context.instanceID
                add.requestID = UUID().uuidString
                add.kind = .addToArchive
                add.sources = [inspected.member.archiveSource, extraRes.archiveSource]
                let added = try await actions.watch(try await actions.archive(add, password: "").summary)
                #expect(added.summary.state == .succeeded)
                #expect(try stagingFiles(in: volume).isEmpty)

                // 3. Extract a single member from the exFAT ZIP to exFAT.
                let updatedZip = try LocalFiles.resource(at: zipURL, source: source.context.source)
                let inspected2 = try await actions.inspectArchive(updatedZip)
                var query = DirectoryPageQuery()
                query.location.source = source.context.source
                query.location.address = inspected2.member.address
                query.window.limit = 16
                let page = try await actions.archivePage(query)
                let member = try #require(page.entries.first { $0.resource.displayName == "extra.txt" })
                let extractDir = volume.appending(path: "extracted")
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: false)
                let extractLoc = try LocalFiles.resource(at: extractDir, source: source.context.source).transferLocation
                var extract = FileActionPlan()
                extract.instanceID = source.context.instanceID
                extract.requestID = UUID().uuidString
                extract.kind = .copy
                extract.sources = [member.resource.archiveSource]
                extract.destination = try #require(extractLoc.fileLocation)
                let extracted = try await actions.watch(try await actions.archive(extract, password: "").summary)
                #expect(extracted.summary.state == .succeeded)
                #expect(try Data(contentsOf: extractDir.appending(path: "extra.txt")) == Data("extra".utf8))
                #expect(try stagingFiles(in: extractDir).isEmpty)
            }
        }
    }
}
