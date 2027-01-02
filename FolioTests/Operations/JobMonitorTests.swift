import Foundation
import SQLite3
import Testing
import UserNotifications
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct JobMonitorTests {
    @Test func permissionWarningsSurviveSerializationWithoutCountingAsFailures() throws {
        var job = FolioJobSnapshot()
        job.summary.state = .succeeded
        job.summary.kind = .copy
        var item = FolioJobItemResult()
        item.state = .completed
        item.permissionsNotPreserved = true
        job.items = [item]
        let decoded = try PropertyListDecoder().decode(FolioJobSnapshot.self, from: PropertyListEncoder().encode(job))
        #expect(decoded.hasPermissionWarning)
        #expect(!decoded.needsAttention && decoded.itemFailures.isEmpty)
        #expect(decoded.itemCounts == "已完成 1")
        job.summary.selectedCount = 1000
        #expect(job.itemCounts == "共 1000 项")
        job.items[0].state = .failed
        #expect(job.hasPermissionWarning && job.needsAttention)
        #expect(job.itemFailures.count == 1)
    }

    @Test func verificationStatePresentationFormatsStatusCountsAndByteProgress() throws {
        var job = FolioJobSnapshot()
        job.summary.kind = .copy
        job.summary.state = .running
        job.summary.bytesTotal = 4_096
        job.summary.bytesDone = 4_096
        job.summary.verification = VerifyProgress(bytesDone: 1_024, bytesTotal: 4_096)
        var item = FolioJobItemResult()
        item.index = 0
        item.state = .running
        item.verifying = true
        job.items = [item]

        #expect(job.isVerifying)
        #expect(job.stateDescription == "校验中")
        #expect(job.itemCounts == "校验中 1")
        #expect(job.byteProgress == "已校验 \(UInt64(1_024).jobSize) / \(UInt64(4_096).jobSize)")
        #expect(job.items[0].displayStatusText == "校验中")

        // Pausing preserves verification progress while showing paused state.
        job.summary.state = .paused
        #expect(!job.isVerifying)
        #expect(job.stateDescription == "已暂停")
        #expect(job.itemCounts == "已暂停 1")
        #expect(job.byteProgress == "已校验 \(UInt64(1_024).jobSize) / \(UInt64(4_096).jobSize)")

        // Zero-byte verification shows generic verifying label.
        job.summary.state = .running
        job.summary.verification = VerifyProgress(bytesDone: 0, bytesTotal: 0)
        #expect(job.byteProgress == "正在校验")

        // Persisted plist round-trip keeps verification optional and decodable.
        let decoded = try PropertyListDecoder().decode(FolioJobSnapshot.self, from: PropertyListEncoder().encode(job))
        #expect(decoded.summary.verification == job.summary.verification)
        #expect(decoded.items[0].verifying == true)

        // Menu bar snapshot formats verifying state and progress without stale transfer speed.
        var summary = FolioJobSummary()
        summary.instanceID = "inst"
        summary.jobID = "job-1"
        summary.requestID = "req-1"
        summary.kind = .copy
        summary.state = .running
        summary.bytesTotal = 4_096
        summary.bytesDone = 4_096
        summary.verification = VerifyProgress(bytesDone: 2_048, bytesTotal: 4_096)
        var queue = FolioQueueSnapshot()
        queue.instanceID = "inst"
        let menuBar = try MenuBarSnapshot(instance: "inst", jobs: [summary], queue: queue,
                                          page: FolioMessagePage(), previous: nil)
        #expect(menuBar.detail(summary) == "校验中 · 已校验 \(UInt64(2_048).jobSize) / \(UInt64(4_096).jobSize)")
        summary.state = .paused
        #expect(menuBar.detail(summary) == "已暂停 · 已校验 \(UInt64(2_048).jobSize) / \(UInt64(4_096).jobSize)")

        // Backward-compatibility: legacy plist payloads missing new optional keys decode cleanly.
        let legacyPlanData = try PropertyListEncoder().encode(FileActionPlan())
        var legacyPlanDict = try #require(try PropertyListSerialization.propertyList(from: legacyPlanData, format: nil) as? [String: Any])
        legacyPlanDict.removeValue(forKey: "verifyContent")
        let strippedPlan = try PropertyListSerialization.data(fromPropertyList: legacyPlanDict, format: .binary, options: 0)
        let decodedPlan = try PropertyListDecoder().decode(FileActionPlan.self, from: strippedPlan)
        #expect(decodedPlan.verifyContent == nil)

        let legacySnapData = try PropertyListEncoder().encode(FolioJobSnapshot())
        let decodedLegacySnap = try PropertyListDecoder().decode(FolioJobSnapshot.self, from: legacySnapData)
        #expect(decodedLegacySnap.summary.verification == nil)
    }

    @Test func compactHistoryRetainsMatchingJobWithNoOrdinaryRows() {
        var record = FolioHistoryRecord()
        record.job.summary.kind = .copy
        record.job.summary.selectedCount = 1000
        #expect(record.matchingItems("  复制 ", file: nil)?.isEmpty == true)
        #expect(record.matchingItems("", file: FolioResourceID()) == nil)
        #expect(record.matchingItems("没有这个文件", file: nil) == nil)
    }

    @Test(arguments: [true, false])
    func reopenWaitingCopyAndDecide(keepBoth: Bool) async throws {
        try await withFiles { source, directory, root in
            let item = try #require(directory.items.first { $0.name == "Draft.txt" })
            let target = try #require(directory.items.first { $0.name == "Archive" }?.destination)
            let first = JobMonitor()
            await first.connect(source)
            let accepted = try await source.actions.submit(.copy([item], to: target))
            first.submitted(accepted)
            let waiting = try await snapshot(first, in: .waiting)
            #expect(waiting.isTracking && waiting.stateDescription == "等待决定")
            #expect(waiting.itemCounts == "等待决定 1")
            #expect(waiting.byteProgress == "0 B / 3 B")
            let itemResult = try #require(waiting.conflicts.first)
            #expect(itemResult.sourcePath?.hasSuffix("/Draft.txt") == true)
            #expect(itemResult.conflict.existing.jobPath.hasSuffix("/Archive/Draft.txt"))
            #expect(!itemResult.conflict.existing.jobAttributes.isEmpty)
            first.disconnect()
            try await source.actions.prepareToQuit()

            let context = FolioContext(dataDirectory: root.appending(path: "data"), initialDirectory: root)
            let second = JobMonitor()
            await second.connect(LocalDirectorySource(context: context))
            defer { second.disconnect() }
            let restored = try await snapshot(second, in: .waiting)
            #expect(restored == waiting)
            #expect(second.canResolve(restored))
            await second.resolve(itemResult.conflict, in: restored, decision: keepBoth ? .keepBoth : .skip)
            let result = try await snapshot(second, in: keepBoth ? .succeeded : .partial)
            #expect(result.summary.jobID == accepted.summary.jobID)
            #expect(result.stateDescription == (keepBoth ? "已完成" : "已跳过"))
            #expect(!result.isTracking && !second.canResolve(result))
            #expect(result.conflicts.isEmpty)
            #expect(second.errorMessage == nil)
            second.submitted(waiting)
            #expect(second.jobs == [result])
            let output = root.appending(path: "Archive/Draft 2.txt")
            #expect(try Data(contentsOf: root.appending(path: "Archive/Draft.txt")) == Data("old".utf8))
            #expect(FileManager.default.fileExists(atPath: output.path) == keepBoth)
            if keepBoth {
                #expect(try Data(contentsOf: output) == Data("new".utf8))
                #expect(result.items.first?.output.jobPath == output.path)
            }
        }
    }

    @Test func completionWhileHiddenAndChangedTargetAreReconciledByJobID() async throws {
        try await withFiles { source, directory, root in
            let monitor = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect() }
            let accepted = try await source.actions.submit(.createFile(name: "Draft.txt", in: directory.location))
            monitor.submitted(accepted)
            let waiting = try await snapshot(monitor, in: .waiting)
            let original = try #require(waiting.conflicts.first?.conflict)
            try Data("changed".utf8).write(to: root.appending(path: "Draft.txt"), options: .atomic)
            await monitor.resolve(original, in: waiting, decision: .keepBoth)
            let updated = try await snapshot(monitor, in: .waiting, after: waiting.summary.revision)
            let current = try #require(updated.conflicts.first?.conflict)
            #expect(current.conflictID != original.conflictID)
            await monitor.resolve(original, in: waiting, decision: .skip)
            #expect(monitor.jobs == [updated])
            #expect(monitor.errorMessage == nil)
            monitor.disconnect()
            #expect(!monitor.canResolve(updated))
            let decision = try await source.actions.resolve(current, in: updated.summary, decision: .skip)
            let done = try await source.actions.watch(decision.summary)
            #expect(try await source.actions.listJobs().isEmpty)
            await monitor.connect(source)
            #expect(try await snapshot(monitor, in: .partial) == done)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Draft 2.txt").path))
        }
    }

    @Test func failedItemRemainsInspectableAfterReopen() async throws {
        try await withFiles { source, directory, _ in
            let name = String(repeating: "x", count: 1024)
            let job = try await source.actions.submit(.createFile(name: name, in: directory.location))
            let failed = try await source.actions.watch(job.summary)
            try #require(failed.summary.state == .failed)
            let monitor = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect() }
            #expect(monitor.jobs.isEmpty)
            await monitor.refresh()
            #expect(monitor.jobs == [failed])
            #expect(monitor.hidesCompleted && monitor.visibleJobs == [failed])
            #expect(failed.needsAttention)
            #expect(failed.itemCounts == "失败 1")
            #expect(failed.itemFailures.first?.failure.isEmpty == false)
            monitor.disconnect()
            await monitor.connect(source)
            #expect(monitor.errorMessage == nil)
            #expect(monitor.jobs == [failed])
        }
    }

    @Test func clearPanelHistoryPreservesLiveJobsAndSubsequentResults() async throws {
        try await withFiles { source, directory, root in
            let monitor = JobMonitor()
            let other = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect(); other.disconnect() }
            let conflict = try await source.actions.submit(.createFile(name: "Draft.txt", in: directory.location))
            monitor.submitted(conflict)
            let waiting = try await snapshot(monitor, in: .waiting)
            for index in 1...11 {
                let accepted = try await source.actions.submit(.createFile(name: "New-\(index)", in: directory.location))
                monitor.submitted(try await source.actions.watch(accepted.summary))
            }
            let records = try await source.actions.history()
            #expect(records.count == 11)
            #expect(monitor.hidesCompleted && monitor.visibleJobs == [waiting])
            await other.connect(source)
            await other.refresh()
            other.hidesCompleted = false
            _ = try await snapshot(other, in: .waiting)
            try #require(other.visibleJobs.count == 11)
            await monitor.clearHistory()
            #expect(monitor.errorMessage == nil)
            monitor.hidesCompleted = false
            await monitor.refresh()
            #expect(monitor.visibleJobs == [waiting])
            #expect(other.visibleJobs == [waiting])
            #expect(!monitor.canClearHistory && !other.canClearHistory)
            #expect(try await source.actions.history() == records)
            #expect(try await source.actions.job(records[0].job.summary) == records[0].job)
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "New-1").path))

            await monitor.control(.cancel, in: waiting)
            let cancelled = try await snapshot(monitor, in: .cancelled)
            let next = try await source.actions.submit(.createFile(name: "Next", in: directory.location))
            let done = try await source.actions.watch(next.summary)
            monitor.submitted(done)
            #expect(monitor.visibleJobs == [done, cancelled])
            monitor.disconnect()
            other.disconnect()
            try await source.actions.prepareToQuit()
            let context = FolioContext(dataDirectory: source.context.dataDirectory, initialDirectory: root)
            let restored = JobMonitor()
            defer { restored.disconnect() }
            let reopened = LocalDirectorySource(context: context)
            await restored.connect(reopened)
            await restored.refresh()
            #expect(restored.visibleJobs.isEmpty)
            restored.hidesCompleted = false
            #expect(restored.visibleJobs == [done, cancelled])
            let inbox = JobInbox(source: reopened, badge: { _ in }, notify: { _ in })
            await inbox.refresh()
            #expect(inbox.page.messages.contains { $0.job == records[0].job.summary })
        }
    }

    @Test func removesOnlyOneFinishedRecordAcrossWindowsAndRelaunch() async throws {
        try await withFiles { source, directory, root in
            let monitor = JobMonitor()
            let other = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect(); other.disconnect() }
            let pending = try await source.actions.submit(.createFile(name: "Draft.txt", in: directory.location))
            monitor.submitted(pending)
            let waiting = try await snapshot(monitor, in: .waiting)
            let first = try await source.actions.submit(.createFile(name: "First.txt", in: directory.location))
            let second = try await source.actions.submit(.createFile(name: "Second.txt", in: directory.location))
            let removed = try await source.actions.watch(first.summary)
            let kept = try await source.actions.watch(second.summary)
            monitor.hidesCompleted = false
            other.hidesCompleted = false
            await monitor.refresh()
            await other.connect(source)
            await other.refresh()
            try #require(other.visibleJobs.count == 3)

            await #expect(throws: ActionFailure.self) {
                try await source.actions.removeJobHistory(pending.summary)
            }
            let journal = source.context.dataDirectory.appending(path: "operations.sqlite3")
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            try #require(sqlite3_open_v2(journal.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
            try #require(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
            await monitor.removeHistory(removed)
            #expect(monitor.errorMessage != nil)
            #expect(monitor.visibleJobs.contains(removed))
            #expect(other.visibleJobs.contains(removed))
            try #require(sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK)

            await monitor.removeHistory(removed)
            #expect(monitor.errorMessage == nil)
            #expect(Set(monitor.visibleJobs.map(\.summary.jobID)) == [waiting.summary.jobID, kept.summary.jobID])
            #expect(Set(other.visibleJobs.map(\.summary.jobID)) == [waiting.summary.jobID, kept.summary.jobID])
            #expect(try await source.actions.history().contains { $0.job == removed })
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "First.txt").path))

            monitor.disconnect()
            other.disconnect()
            try await source.actions.prepareToQuit()
            let context = FolioContext(dataDirectory: source.context.dataDirectory, initialDirectory: root)
            let reopened = LocalDirectorySource(context: context)
            let restored = JobMonitor()
            defer { restored.disconnect() }
            restored.hidesCompleted = false
            await restored.connect(reopened)
            await restored.refresh()
            _ = try await snapshot(restored, in: .waiting)
            #expect(Set(restored.visibleJobs.map(\.summary.jobID)) == [waiting.summary.jobID, kept.summary.jobID])
            let inbox = JobInbox(source: reopened, badge: { _ in }, notify: { _ in })
            await inbox.refresh()
            #expect(inbox.page.messages.contains { $0.job == removed.summary })
            await restored.clearHistory()
            #expect(restored.visibleJobs.map(\.summary.jobID) == [waiting.summary.jobID])
            restored.disconnect()
            try await reopened.actions.prepareToQuit()
        }
    }

    @Test func recentResultsNeverDisplaceWaitingJobsOrTheirNewDecisions() async throws {
        try await withFiles { source, directory, _ in
            let accepted = try await source.actions.submit(.createFile(name: "Draft.txt", in: directory.location))
            let monitor = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect() }
            let waiting = try await snapshot(monitor, in: .waiting)
            for index in 1...11 {
                let action = FileAction.createFile(name: "Output-\(index)", in: directory.location)
                let recent = try await source.actions.submit(action)
                monitor.submitted(try await source.actions.watch(recent.summary))
            }
            #expect(monitor.jobs.count == 11)
            #expect(monitor.jobs.filter(\.isTracking) == [waiting])
            let conflict = try #require(waiting.conflicts.first?.conflict)
            await monitor.resolve(conflict, in: waiting, decision: .skip)
            let skipped = try await snapshot(monitor, in: .partial)
            #expect(skipped.summary.jobID == accepted.summary.jobID)
            #expect(monitor.jobs.count == 10)
            #expect(monitor.jobs.first == skipped)
            #expect(monitor.visibleJobs.isEmpty)
        }
    }

    @Test func filtersInstancesAndKeepsTheLatestProgressWithSeparateCounts() async throws {
        try await withFiles { source, directory, _ in
            let accepted = try await source.actions.submit(.createFile(name: "Done.txt", in: directory.location))
            let done = try await source.actions.watch(accepted.summary)
            let monitor = JobMonitor()
            await monitor.connect(source)
            monitor.disconnect()
            var foreign = done
            foreign.summary.instanceID = "another-localFiles"
            monitor.submitted(foreign)
            #expect(monitor.jobs.isEmpty)

            var progress = done
            progress.summary.state = .running
            progress.summary.revision += 1
            progress.summary.bytesDone = 500
            progress.summary.clearBytesTotal()
            progress.items = [FolioItemState.completed, .skipped, .failed, .running, .pending, .waiting]
                .enumerated().map { index, state in
                    var item = FolioJobItemResult()
                    item.state = state
                    item.index = UInt64(index)
                    return item
                }
            #expect(progress.byteProgress?.hasPrefix("已传输") == true)
            #expect(progress.itemCounts == "已完成 1 · 已跳过 1 · 等待决定 1 · 失败 1 · 进行中 1 · 未开始 1")
            progress.summary.bytesTotal = 1000
            #expect(progress.byteProgress?.contains(" / ") == true)
            monitor.submitted(progress)
            monitor.submitted(done)
            #expect(monitor.jobs == [progress])
        }
    }

    @Test(arguments: [false, true])
    func pauseSurvivesClosingMonitorAndOnlyRemainingWorkRuns(cancel: Bool) async throws {
        try await withFiles { source, directory, root in
            let files = FileManager.default
            // Many small, independently committed items give the main actor time
            // to pause the job before the last item finishes.
            let names = (0..<112).map { "Block-\($0).txt" }
            for name in names { try Data(name.utf8).write(to: root.appending(path: name)) }
            let fresh = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            let items = fresh.items.filter { $0.name.hasPrefix("Block-") }
            try #require(items.count == names.count)
            let target = try #require(directory.items.first { $0.name == "Archive" }?.destination)
            let monitor = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect() }
            let accepted = try await source.actions.submit(.copy(items, to: target))
            monitor.submitted(accepted)
            #expect(monitor.canControl(.pause, in: accepted))
            await monitor.control(.pause, in: accepted)
            let paused = try await snapshot(monitor, in: .paused)
            #expect(paused.stateDescription == "已暂停")
            #expect(paused.isTracking)
            #expect(!monitor.canControl(.pause, in: paused))
            #expect(!monitor.canControl(.retryFailed, in: paused))
            monitor.disconnect()
            #expect(!monitor.canControl(.resume, in: paused))
            try await Task.sleep(for: .milliseconds(100))
            await monitor.connect(source)
            #expect(try await source.actions.job(paused.summary) == paused)
            #expect(monitor.canControl(.resume, in: paused))
            #expect(monitor.canControl(.cancel, in: paused))
            let command: FolioJobControl = cancel ? .cancel : .resume
            await monitor.control(command, in: paused)
            await monitor.control(command, in: paused)
            let finished = try await snapshot(monitor, in: cancel ? .cancelled : .succeeded)
            #expect(finished.summary.jobID == accepted.summary.jobID)
            #expect(finished.controls.isEmpty)
            #expect(monitor.errorMessage == nil)
            #expect(try await source.actions.listJobs(activeOnly: false).count == 1)
            let output = root.appending(path: "Archive")
            let completed = paused.items.filter { $0.state == .completed }
            let actual = try files.contentsOfDirectory(atPath: output.path).filter { $0.hasPrefix("Block-") }
            #expect(actual.count == (cancel ? completed.count : names.count))
            for name in actual {
                #expect(try Data(contentsOf: output.appending(path: name)) == Data(name.utf8))
            }
        }
    }

    @Test func repeatedRetryOnlyCreatesTheMissingFailedLeaf() async throws {
        try await withFiles { source, directory, root in
            let monitor = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect() }
            let action = FileAction.createFiles(relativePaths: ["Done.txt", "Draft.txt"], in: directory.location)
            let accepted = try await source.actions.submit(action)
            monitor.submitted(accepted)
            let partial = try await snapshot(monitor, in: .partial)
            #expect(partial.items.map(\.state) == [.completed, .failed])
            #expect(partial.controls == [.retryFailed])
            #expect(monitor.visibleJobs == [partial])
            let files = FileManager.default
            let done = root.appending(path: "Done.txt")
            try files.removeItem(at: done)
            let draft = root.appending(path: "Draft.txt")
            try files.moveItem(at: draft, to: root.appending(path: "Original.txt"))
            async let first: Void = monitor.control(.retryFailed, in: partial)
            async let duplicate: Void = monitor.control(.retryFailed, in: partial)
            _ = await (first, duplicate)
            await monitor.control(.retryFailed, in: partial)
            let child = try await snapshot(monitor, in: .succeeded)
            #expect(child.items.count == 1)
            #expect(child.items.first?.output.displayName == "Draft.txt")
            #expect(try Data(contentsOf: draft).isEmpty)
            #expect(!files.fileExists(atPath: done.path))
            #expect(try await source.actions.listJobs(activeOnly: false).count == 2)
            #expect(monitor.jobs.allSatisfy { $0.controls.isEmpty })
            #expect(monitor.visibleJobs.map(\.summary) == [partial.summary])
            #expect(monitor.errorMessage == nil)
            let history = try await source.actions.history()
            #expect(history.count == 2)
            #expect(history.last?.job.items == partial.items)
        }
    }

    private func snapshot(_ monitor: JobMonitor, in state: FolioJobState,
                          after revision: UInt64 = 0) async throws -> FolioJobSnapshot {
        for _ in 0..<250 {
            if let job = monitor.jobs.first(where: { $0.summary.state == state && $0.summary.revision > revision }) {
                return job
            }
            if let error = monitor.errorMessage { throw ActionFailure.rejected(error) }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ActionFailure.rejected("未等到任务状态 \(state)，当前 \(monitor.jobs.map(\.stateDescription))")
    }

    private func withFiles(_ check: (LocalDirectorySource, BrowserDirectory, URL) async throws -> Void) async throws {
        let files = FileManager.default
        let root = URL.temporaryDirectory.appending(path: "j\(UUID().uuidString.prefix(8))")
        let archive = root.appending(path: "Archive")
        let data = root.appending(path: "data")
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: archive, withIntermediateDirectories: false)
        try Data("new".utf8).write(to: root.appending(path: "Draft.txt"))
        try Data("old".utf8).write(to: archive.appending(path: "Draft.txt"))
        let context = FolioContext(dataDirectory: data, initialDirectory: root)
        let source = LocalDirectorySource(context: context)
        let directory = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
        try #require(directory.location.fileLocation?.address.local.path == Data(root.path.utf8))
        try await check(source, directory, root)
    }
}

extension JobMonitorTests {
    @Test func deletingActiveSpacePreservesWaitingCopyAndBothFiles() async throws {
        try await withFiles { source, directory, root in
            let url = root.appending(path: "data/windows.json")
            let store = try WindowSessionStore(url: url)
            let session = store.open(UUID(), multiple: false) { _ in }
            let original = session.space
            let draft = SpaceConfiguration(name: "临时")
            try store.addSpace(draft)
            try store.activate(draft.id, in: session)
            await session.connect(source)
            let monitor = session.jobs
            defer { monitor.disconnect() }
            let item = try #require(directory.items.first { $0.name == "Draft.txt" })
            let target = try #require(directory.items.first { $0.name == "Archive" }?.destination)
            monitor.submitted(try await source.actions.submit(.copy([item], to: target)))
            let waiting = try await snapshot(monitor, in: .waiting)
            try store.removeSpace(draft.id)
            #expect(session.space == original)
            #expect(session.jobs === monitor)
            #expect(monitor.canResolve(waiting))
            #expect(try await source.actions.job(waiting.summary) == waiting)
            #expect(try await source.actions.listJobs(activeOnly: false) == [waiting.summary])
            #expect(try Data(contentsOf: root.appending(path: "Draft.txt")) == Data("new".utf8))
            #expect(try Data(contentsOf: root.appending(path: "Archive/Draft.txt")) == Data("old".utf8))
            let restored = try WindowSessionStore(url: url).open(UUID(), multiple: false) { _ in }
            #expect(restored.snapshot.jobs == [SavedJob(waiting.summary)])
            let conflict = try #require(waiting.conflicts.first?.conflict)
            await monitor.resolve(conflict, in: waiting, decision: .skip)
            let finished = try await snapshot(monitor, in: .partial)
            #expect(finished.summary.jobID == waiting.summary.jobID)
        }
    }
}

extension JobMonitorTests {
    @Test func manualQueueUsesSchedulerOrderAndRealTransferBudgets() async throws {
        try await withFiles { source, directory, root in
            let queue = JobQueue()
            queue.bind(source.actions)
            await queue.refresh()
            try #require(queue.snapshot?.parallelism == 0)
            await queue.change(.parallelism(1))
            await queue.change(.manual(true))
            await queue.change(.globalLimit(4_000))
            try #require(queue.editError == nil)
            let target = try #require(directory.items.first { $0.name == "Archive" }?.destination)
            let data = Data(repeating: 25, count: 256 * 1024)
            let names = ["Alpha", "Bravo", "Charlie"]
            for name in names { try data.write(to: root.appending(path: name)) }
            let fresh = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            var jobs = [FolioJobSnapshot]()
            for name in names {
                let file = try #require(fresh.items.first { $0.name == name })
                jobs.append(try await source.actions.submit(.copy([file], to: target)))
            }
            let ids = jobs.map(\.summary.jobID)
            try await wait(queue, for: [.manual, .manual, .manual])
            #expect(queue.snapshot?.entries.map(\.jobID) == ids)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Archive").path) == ["Draft.txt"])
            await queue.change(.swap(ids[1]), jobID: ids[0])
            await queue.change(.priority(.high), jobID: ids[2])
            let order = [ids[2], ids[1], ids[0]]
            let rows = queue.ordered(jobs)
            #expect(rows.map(\.id) == order)
            #expect(rows.compactMap { $0.entry?.jobID } == order)
            for id in ids.prefix(2) { await queue.change(.jobLimit(1), jobID: id) }
            await queue.change(.manual(false))
            try await wait(queue, for: [.executing, .capacity, .capacity])
            #expect(queue.snapshot?.entries.map(\.jobID) == order)
            try await Task.sleep(for: .milliseconds(450))
            await queue.refresh()
            let first = try #require(queue.snapshot?.entries.first)
            #expect(first.bytesDone > 0 && first.bytesDone <= first.activeMicros / 250 + 400)
            #expect(first.hasRemainingSeconds && first.hasRemainingBytes)
            #expect(queue.rates[ids[2]]?.values.last ?? 0 > 0)
            await queue.change(.globalLimit(0))
            try await wait(queue, for: [.executing, .capacity])
            #expect(queue.snapshot?.entries.first?.jobID == ids[1])
            #expect(try Data(contentsOf: root.appending(path: "Archive/Charlie")) == data)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Archive/Alpha").path))
            await queue.change(.parallelism(2))
            try await wait(queue, for: [.executing, .executing])
            #expect(queue.snapshot?.entries.map(\.jobLimit) == [1, 1])
            await queue.change(.jobLimit(0), jobID: ids[1])
            try await wait(queue, for: [.executing])
            await queue.change(.jobLimit(0), jobID: ids[0])
            try await wait(queue, for: [])
            for name in names { #expect(try Data(contentsOf: root.appending(path: "Archive/\(name)")) == data) }
        }
    }

    @Test func staleQueueChangesRollBackAndShowCurrentValues() async throws {
        try await withFiles { source, directory, _ in
            let first = JobQueue()
            let second = JobQueue()
            for queue in [first, second] {
                queue.bind(source.actions)
                await queue.refresh()
            }
            let old = try #require(first.snapshot)
            #expect(old.preview(.parallelism(8), for: "").parallelism == 8)
            await second.change(.manual(true))
            await first.change(.parallelism(8))
            #expect(!first.editing && first.editError?.contains("队列已变化") == true)
            #expect(first.snapshot?.parallelism == 0 && first.snapshot?.manual == true)
            let accepted = try await source.actions.submit(.createFile(name: "Held.txt", in: directory.location))
            try await wait(first, for: [.manual])
            try await wait(second, for: [.manual])
            let id = accepted.summary.jobID
            await second.change(.priority(.immediate), jobID: id)
            let done = try await source.actions.watch(accepted.summary)
            #expect(done.summary.state == .succeeded)
            await first.change(.priority(.background), jobID: id)
            #expect(first.editError != nil && !first.editing)
            #expect(first.snapshot?.entries.isEmpty == true)
            #expect(first.snapshot?.manual == true)
            await first.change(.manual(false))
            #expect(first.editError == nil && first.snapshot?.manual == false)
            await first.change(.globalLimit(250))
            #expect(first.snapshot?.globalLimit == 250 && first.editError == nil)
        }
    }

    @Test func rateSamplesExcludeWaitsAndStayBounded() {
        var row = FolioQueueEntry()
        var series = JobRates()
        row.phase = .executing
        for n in 0...60 {
            row.activeMicros = UInt64(n) * 500_000
            row.bytesDone = UInt64(n) * 500
            series.sample(row)
        }
        row.phase = .capacity
        series.sample(row)
        row.phase = .executing
        series.sample(row)
        #expect(series.values == Array(repeating: 1_000, count: 45))
    }

    private func wait(_ queue: JobQueue, for phases: [FolioQueueEntry.Phase]) async throws {
        for _ in 0..<160 {
            await queue.refresh()
            if queue.snapshot?.entries.map(\.phase) == phases { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ActionFailure.rejected("未等到 \(phases)，当前 \(String(describing: queue.snapshot))，\(queue.editError ?? "")")
    }
}

extension JobMonitorTests {
    @Test func reviewedPreScanPinsEveryRevisionAndReopensWithoutApplyingSavedReplacement() async throws {
        try await withFiles { source, directory, root in
            let archive = directory.items.first { $0.name == "Archive" }
            let target = try #require(archive?.destination)
            let names = ["Alpha.txt", "Bravo.txt", "Draft.txt"]
            for name in names.prefix(2) {
                try Data("new".utf8).write(to: root.appending(path: name))
                try Data("old".utf8).write(to: root.appending(path: "Archive/" + name))
            }
            let fresh = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            let items = fresh.items.filter { names.contains($0.name) }
            let accepted = try await source.actions.submit(.copy(items, to: target), timing: .preScan)
            let monitor = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect() }
            monitor.submitted(accepted)
            let waiting = try await snapshot(monitor, in: .waiting)
            try #require(waiting.conflicts.count == 3)
            var decision = FolioConflictDecision()
            decision.query = waiting.summary.conflictQuery(waiting.conflicts[1].conflict)
            let details = try await source.actions.review(decision.query)
            #expect(details.source.displayName == names[1])
            #expect(details.source.sizeBytes == 3 && details.source.hasModifiedUnixMillis)
            #expect(details.suggestion == .unspecified)
            #expect(Set(details.available) == [.skip, .keepBoth, .rename, .replace, .replaceIfOlder,
                                                .replaceIfSmaller, .skipIfIdentical])
            decision.scope = .saveRule
            decision.choice = .replace
            let pending = try await monitor.decide(decision, in: waiting)
            #expect(pending.summary.state == .waiting && pending.conflicts.count == 2)
            monitor.disconnect()
            decision.query = waiting.summary.conflictQuery(waiting.conflicts[0].conflict)
            // The second ID is still live. Even an item decision based on the
            // previous set must fail before any write or change to preferences.
            for scope in [FolioConflictDecision.Scope.item, .remaining, .saveRule] {
                decision.scope = scope
                decision.choice = .skip
                do {
                    _ = try await source.actions.decide(decision, in: waiting.summary)
                    Issue.record("任务接受了过期决定")
                } catch { #expect(error.localizedDescription.contains("刷新")) }
            }
            await monitor.connect(source)
            let remaining = try await snapshot(monitor, in: .waiting)
            #expect(remaining == pending)
            decision.query = remaining.summary.conflictQuery(remaining.conflicts[0].conflict)
            let rule = try await source.actions.review(decision.query)
            #expect(rule.suggestion == .replace)
            for name in names {
                #expect(try Data(contentsOf: root.appending(path: "Archive/" + name)) == Data("old".utf8))
            }
            decision.scope = .remaining
            decision.choice = .rename
            decision.name = "unsafe.txt"
            do {
                _ = try await monitor.decide(decision, in: remaining)
                Issue.record("改名不应应用到剩余项目")
            } catch { #expect(error is ActionFailure) }
            decision.clearName()
            decision.choice = .keepBoth
            _ = try await monitor.decide(decision, in: remaining)
            _ = try await snapshot(monitor, in: .succeeded)
            for name in ["Alpha 2.txt", "Bravo.txt", "Draft 2.txt"] {
                #expect(try Data(contentsOf: root.appending(path: "Archive/" + name)) == Data("new".utf8))
            }
        }
    }

    @Test(arguments: [TransferTiming.deferred, .pauseOnConflict])
    func reviewedDirectoryMergeHonorsTiming(_ timing: TransferTiming) async throws {
        try await withFiles { source, directory, root in
            let archive = directory.items.first { $0.name == "Archive" }
            let target = try #require(archive?.destination)
            for path in ["Books", "Archive/Books"] {
                try FileManager.default.createDirectory(at: root.appending(path: path), withIntermediateDirectories: false)
            }
            try Data("in".utf8).write(to: root.appending(path: "Books/Fresh"))
            try Data("out".utf8).write(to: root.appending(path: "Archive/Books/Existing"))
            try Data("tail".utf8).write(to: root.appending(path: "Tail.txt"))
            let fresh = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            let items = fresh.items.filter { ["Books", "Tail.txt"].contains($0.name) }
            let accepted = try await source.actions.submit(.copy(items, to: target), timing: timing)
            let monitor = JobMonitor()
            await monitor.connect(source)
            defer { monitor.disconnect() }
            monitor.submitted(accepted)
            let waiting = try await snapshot(monitor, in: .waiting)
            let conflict = try #require(waiting.conflicts.first?.conflict)
            var decision = FolioConflictDecision()
            decision.query = waiting.summary.conflictQuery(conflict)
            let review = try await source.actions.review(decision.query)
            #expect(Set(review.available) == [.mergeDirectories, .keepBoth, .skip, .rename])
            let tail = root.appending(path: "Archive/Tail.txt")
            #expect(FileManager.default.fileExists(atPath: tail.path) == (timing == .deferred))
            decision.choice = .mergeDirectories
            _ = try await monitor.decide(decision, in: waiting)
            _ = try await snapshot(monitor, in: .succeeded)
            #expect(try Data(contentsOf: tail) == Data("tail".utf8))
            #expect(try Data(contentsOf: root.appending(path: "Archive/Books/Fresh")) == Data("in".utf8))
            #expect(try Data(contentsOf: root.appending(path: "Archive/Books/Existing")) == Data("out".utf8))
        }
    }
}

extension JobMonitorTests {
    @Test func recoveryClassificationsKeepDestructiveStepsOutOfResume() {
        typealias State = FolioRecoveryEntry.State
        #expect(State.waitingForSource.title == "等待重连")
        #expect(State.canResume.title == "可继续")
        #expect(State.redoArchive.title == "需重做")
        for state in [State.conflict, .overwrite, .delete, .moveSourceRemoval, .uncertain] {
            #expect(state.title == "待重新确认")
            #expect(!state.guidance.isEmpty)
        }
    }

    @Test func pausedRecoveryPinsTheSessionAndTheTargetAndResumesOneIndex() async throws {
        try await withFiles { original, _, root in
            var source = original
            let files = FileManager.default
            let bytes = Data(repeating: 0x44, count: 4_000_000)
            try bytes.write(to: root.appending(path: "First.bin"))
            try Data("later".utf8).write(to: root.appending(path: "Later.txt"))
            let directory = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
            let items = directory.items.filter { ["First.bin", "Later.txt"].contains($0.name) }
            let archive = directory.items.first { $0.name == "Archive" }
            let target = try #require(archive?.destination)
            let monitor = JobMonitor()
            defer { monitor.disconnect() }
            await monitor.connect(source)
            await monitor.queue.refresh()
            await monitor.queue.change(.globalLimit(256_000))
            try #require(monitor.queue.snapshot?.globalLimit == 256_000)
            let accepted = try await source.actions.submit(.copy(items, to: target))
            let writing = try await source.actions.watch(accepted.summary) { $0.summary.bytesDone == 0 }
            monitor.submitted(writing)
            await monitor.control(.pause, in: writing)
            let paused = try await snapshot(monitor, in: .paused)
            try #require(paused.controls.contains(.resume) && paused.summary.bytesDone > 0)
            let oldSubscription = monitor.subscriptionGeneration
            monitor.disconnect()
            try await source.actions.prepareToQuit()
            let folder = root.appending(path: "Archive")
            let offline = root.appending(path: "Offline")
            try files.moveItem(at: folder, to: offline)
            source = LocalDirectorySource(context: FolioContext(dataDirectory: original.context.dataDirectory, initialDirectory: root))
            await monitor.connect(source)
            await monitor.queue.refresh()
            #expect(monitor.queue.snapshot?.globalLimit == 256_000)
            await monitor.queue.change(.globalLimit(0))
            let job = try await source.actions.job(paused.summary)
            monitor.submitted(job)
            #expect(job.summary.jobID == paused.summary.jobID && job.summary.state == .interrupted)
            #expect(monitor.jobs.first?.recoveryPending == true)
            #expect(monitor.visibleJobs == [job])
            #expect(!monitor.canControl(.resume, in: job))
            let waiting = try await source.actions.recovery(job.summary)
            #expect(waiting.entries.map(\.state) == [.waitingForSource, .uncertain])
            try files.moveItem(at: offline, to: folder)
            let review = try await source.actions.recovery(job.summary)
            try #require(review.entries.map(\.state) == [.canResume, .uncertain])
            var decision = FolioRecoveryDecision()
            decision.query = review.query
            decision.entry = review.entries[0]
            decision.choice = .resume
            do {
                _ = try await monitor.decideRecovery(decision, in: job, generation: oldSubscription)
                Issue.record("重启前的提示不能继续")
            } catch { #expect(error.localizedDescription.contains("核对")) }
            let output = folder.appending(path: "First.bin")
            try Data("winner".utf8).write(to: output)
            let generation = monitor.subscriptionGeneration
            do {
                _ = try await monitor.decideRecovery(decision, in: job, generation: generation)
                Issue.record("目标变化后仍然提交")
            } catch { #expect(error.localizedDescription.contains("核对")) }
            #expect(try Data(contentsOf: output) == Data("winner".utf8))
            let changed = try await source.actions.recovery(job.summary)
            #expect(changed.entries[0].state == .uncertain)
            try files.removeItem(at: output)
            let refreshed = try await source.actions.recovery(job.summary)
            decision.entry = refreshed.entries[0]
            _ = try await monitor.decideRecovery(decision, in: job, generation: generation)
            let remaining = try await snapshot(monitor, in: .interrupted)
            #expect(remaining.summary.jobID == job.summary.jobID)
            #expect(remaining.items.map(\.state) == [.completed, .pending])
            #expect(try Data(contentsOf: output) == bytes)
            #expect(!files.fileExists(atPath: folder.appending(path: "Later.txt").path))
            decision.choice = .skip
            decision.entry = review.entries[1]
            do {
                _ = try await source.actions.decideRecovery(decision, in: job.summary)
                Issue.record("第二项不应接受旧修订")
            } catch { #expect(error.localizedDescription.contains("核对")) }
            let next = try await source.actions.recovery(remaining.summary)
            try #require(next.entries.map(\.index) == [1])
            decision.query = next.query
            decision.entry = next.entries[0]
            let result = try await monitor.decideRecovery(decision, in: remaining, generation: generation)
            #expect(result.items.map(\.state) == [.completed, .skipped])
            #expect(!result.recoveryPending && monitor.resolving.isEmpty)
        }
    }
}

extension JobMonitorTests {
    @Test func menuKeepsMessageSlotsAndCommandPositionsDuringPolling() {
        var preview = MenuBarPreview(snapshot: nil)
        #expect(preview.jobRows == 1 && preview.messageRows == 1)
        preview.update([1])
        preview.update([2, 1])
        preview.update([3, 2, 1])
        #expect(preview.slots == [1, 2, 3])
        preview.update([4, 3, 2])
        #expect(preview.slots == [4, 2, 3])
        preview.update([4, 3])
        #expect(preview.slots == [4, nil, 3])
        preview.update([])
        #expect(preview.slots.allSatisfy { $0 == nil })
        #expect(preview.jobRows == 1 && preview.messageRows == 1)
    }

    @Test func menuPollingPublishesBadgeOnlyWhenUnreadChanges() async throws {
        try await withFiles { source, directory, _ in
            var badges: [UInt64] = []
            let inbox = JobInbox(source: source, badge: { _ in }, notify: { _ in })
            let feed = MenuBarFeed(inbox: inbox) { badges.append($0) }
            await feed.refresh()
            await feed.refresh()
            #expect(badges == [0])
            let job = try await source.actions.submit(.createFile(name: "New", in: directory.location))
            let completed = try await source.actions.watch(job.summary)
            await feed.refresh()
            let newest = try #require(feed.snapshot?.messages.first)
            #expect(newest.job == completed.summary)
            await feed.refresh()
            #expect(badges == [0, 1])
            await feed.clearMessages(through: newest)
            await feed.refresh()
            #expect(badges == [0, 1, 0])
            #expect(feed.snapshot?.messages.isEmpty == true)
        }
    }

    @Test func menuClearSpansPagesAndPreservesNewArrivalsOutsideTheWindowFilter() async throws {
        try await withFiles { source, directory, _ in
            var dockCount: UInt64?
            var menuCount: UInt64?
            let inbox = JobInbox(source: source, badge: { dockCount = $0 }, notify: { _ in })
            let feed = MenuBarFeed(inbox: inbox) { menuCount = $0 }
            var completed: [FolioJobSummary] = []
            for index in 1...50 {
                let job = try await source.actions.submit(.createFile(name: "File-\(index)", in: directory.location))
                completed.append(try await source.actions.watch(job.summary).summary)
            }
            let conflict = try await source.actions.submit(.createFile(name: "Draft.txt", in: directory.location))
            let waiting = try await source.actions.watch(conflict.summary) { $0.summary.state != .waiting }
            await inbox.refresh()
            try #require(inbox.page.hasMore)
            let first = try #require(inbox.page.messages.first)
            await inbox.markOpened(MessageLink(first))
            await inbox.filter(.conflict, unreadOnly: true)
            try #require(inbox.page.messages.isEmpty)
            await feed.refresh()
            let newest = try #require(feed.snapshot?.messages.first)
            #expect(newest.isRead)
            #expect(feed.snapshot?.messages.count == 3)
            #expect(menuCount == 50)

            let next = try await source.actions.submit(.createFile(name: "Later", in: directory.location))
            let done = try await source.actions.watch(next.summary)
            await feed.clearMessages(through: newest)
            #expect(feed.snapshot?.messages.map(\.job) == [done.summary])
            #expect(menuCount == 1 && dockCount == 1)
            #expect(inbox.category == .conflict && inbox.unreadOnly && inbox.page.messages.isEmpty)
            #expect(try await source.actions.job(waiting.summary) == waiting)
            let history = try await source.actions.history().map(\.job.summary)
            #expect(completed.allSatisfy { history.contains($0) })

            let remaining = try #require(feed.snapshot?.messages.first)
            await inbox.markOpened(MessageLink(remaining))
            await feed.refresh()
            #expect(menuCount == 0 && feed.canClear)
            await feed.clearMessages(through: remaining)
            #expect(!feed.canClear && feed.snapshot?.messages.isEmpty == true)
            #expect(menuCount == 0 && dockCount == 0)
            await inbox.filter(.all, unreadOnly: false)
            #expect(inbox.page.messages.isEmpty)
        }
    }

    @Test func menuClearRejectsForeignInstanceWithoutResettingBadges() async throws {
        try await withFiles { source, directory, _ in
            var menuCount: UInt64?
            let inbox = JobInbox(source: source, badge: { _ in }, notify: { _ in })
            let feed = MenuBarFeed(inbox: inbox) { menuCount = $0 }
            let job = try await source.actions.submit(.createFile(name: "New", in: directory.location))
            _ = try await source.actions.watch(job.summary)
            await feed.refresh()
            let message = try #require(feed.snapshot?.messages.first)
            var foreign = message
            foreign.job.instanceID = "foreign"
            await feed.clearMessages(through: foreign)
            #expect(feed.clearError != nil && inbox.editError == nil)
            #expect(menuCount == 1 && inbox.page.unreadCount == 1)
            #expect(feed.snapshot?.messages == [message] && feed.canClear)
            await feed.clearMessages(through: message)
            #expect(feed.clearError == nil && !feed.canClear)
            #expect(menuCount == 0 && inbox.page.unreadCount == 0)
        }
    }

    @Test func menuMessageResolvesOutsideTheFilterAndRejectsClearedOrMismatchedIDs() async throws {
        try await withFiles { source, directory, _ in
            let inbox = JobInbox(source: source, badge: { _ in }, notify: { _ in })
            let job = try await source.actions.submit(.createFile(name: "Draft.txt", in: directory.location))
            let waiting = try await source.actions.watch(job.summary) { $0.summary.state != .waiting }
            await inbox.refresh()
            let message = try #require(inbox.page.messages.first)
            let clear = try #require(inbox.request(.clear, for: message))
            await inbox.filter(.completion, unreadOnly: false)
            #expect(inbox.page.messages.isEmpty)
            await inbox.openMessage(instance: "other", id: message.id, job: waiting.summary.jobID)
            #expect(inbox.selection == nil)
            await inbox.openMessage(instance: waiting.summary.instanceID, id: message.id, job: "old")
            #expect(inbox.selection == nil)
            await inbox.openMessage(instance: waiting.summary.instanceID, id: message.id, job: waiting.summary.jobID)
            #expect(inbox.selection == MessageLink(message))
            inbox.selection = nil
            await inbox.apply(clear)
            await inbox.openMessage(instance: waiting.summary.instanceID, id: message.id, job: waiting.summary.jobID)
            #expect(inbox.selection == nil)
            #expect(try await source.actions.job(waiting.summary) == waiting)
        }
    }

    @Test func inboxKeepsHistoryAndBadgesWhenAuthorizationIsDenied() async throws {
        try await withFiles { source, directory, _ in
            var alerts = [FolioJobMessage]()
            var badges = [UInt64]()
            let inbox = JobInbox(source: source, badge: { badges.append($0) }, notify: { alerts += $0 })
            await inbox.refresh()
            try #require(inbox.isReady && badges.last == 0)
            await inbox.filter(.completion, unreadOnly: false)
            let job = try await source.actions.submit(.createFile(name: "Draft.txt", in: directory.location))
            let waiting = try await source.actions.watch(job.summary) { $0.summary.state != .waiting }
            await inbox.refresh()
            await inbox.refresh()
            try #require(alerts.count == 1)
            #expect(alerts[0].category == .conflict)
            #expect(alerts[0].job == waiting.summary)
            #expect(inbox.page.messages.isEmpty)
            #expect(badges.last == 1)
            let permitted = await MacInbox.permitted(.denied) {
                Issue.record("系统已拒绝授权，不能再次请求")
                return true
            }
            #expect(!permitted)
            let refused = await MacInbox.permitted(.notDetermined) { false }
            #expect(!refused)

            await inbox.filter(.conflict, unreadOnly: true)
            #expect(inbox.page.messages == alerts)
            #expect(inbox.request(.clear) == nil)
            let link = MessageLink(alerts[0])
            await inbox.markOpened(link)
            #expect(inbox.page.messages.isEmpty)
            #expect(badges.last == 0)
            await inbox.filter(.all, unreadOnly: false)
            let unread = try #require(inbox.request(.markUnread, for: alerts[0]))
            await inbox.apply(unread)
            #expect(badges.last == 1)
            #expect(alerts.count == 1)
            let staleClear = try #require(inbox.request(.clear))
            let monitor = JobMonitor()
            defer { monitor.disconnect() }
            monitor.focus(try await source.actions.job(link.job.reference), on: source)
            let conflict = try #require(waiting.conflicts.first)
            await monitor.resolve(conflict.conflict, in: waiting, decision: .keepBoth)
            let done = try await snapshot(monitor, in: .succeeded)
            await inbox.apply(staleClear)
            #expect(inbox.page.messages.map(\.category) == [.completion])
            #expect(badges.last == 1)
            #expect(alerts.count == 1)
            #expect(try await source.actions.job(link.job.reference) == done)
            let clear = try #require(inbox.request(.clear))
            await inbox.apply(clear)
            #expect(inbox.page.messages.isEmpty)
            #expect(badges.last == 0)
            #expect(try await source.actions.history().first?.job.summary == done.summary)
        }
    }

    @Test func inboxRefreshCatchesUpPastFirstPageWithoutReplayingHistory() async throws {
        try await withFiles { source, directory, _ in
            var alerts = [FolioJobMessage]()
            let inbox = JobInbox(source: source, badge: { _ in }, notify: { alerts += $0 })
            let fail = String(repeating: "x", count: 1024)
            let job = try await source.actions.submit(.createFile(name: fail, in: directory.location))
            _ = try await source.actions.watch(job.summary)
            await inbox.refresh()
            #expect(alerts.isEmpty)
            for i in 0...50 {
                let name = i == 0 ? fail : "Empty-\(i)"
                let next = try await source.actions.submit(.createFile(name: name, in: directory.location))
                _ = try await source.actions.watch(next.summary)
            }
            await inbox.refresh()
            try #require(inbox.page.hasMore)
            #expect(inbox.page.unreadCount == 52)
            #expect(alerts.map(\.category) == [.exception])
            #expect(alerts.first?.job != job.summary)
            await inbox.navigate(older: true)
            #expect(inbox.page.messages.map(\.category) == [.exception, .exception])
            #expect(inbox.request(.clear) == nil)
            await inbox.navigate(older: false)
            #expect(inbox.page.messages.count == 50)
            await inbox.filter(.exception, unreadOnly: false)
            let clear = try #require(inbox.request(.clear))
            await inbox.apply(clear)
            #expect(inbox.page.messages.isEmpty)
            #expect(inbox.page.unreadCount == 50)
            #expect(alerts.count == 1)
            await inbox.filter(.all, unreadOnly: false)
            var foreign = try #require(inbox.request(.clear))
            foreign.instanceID = "foreign"
            await inbox.apply(foreign)
            #expect(inbox.editError != nil)
            #expect(inbox.page.unreadCount == 50)
        }
    }

    @Test func notificationCarriesOnlyTheLinkAndOnlyLongCompletionsQualify() async throws {
        var message = FolioJobMessage()
        message.id = 32
        message.job.instanceID = "local"
        message.job.jobID = "job"
        message.job.requestID = "request"
        message.job.kind = .copy
        message.reason = "Private/Draft.txt"
        for category: FolioMessageCategory in [.conflict, .recovery, .exception] {
            message.category = category
            #expect(message.important)
        }
        message.category = .completion
        #expect(!message.important)
        message.elapsedMs = 59_999
        #expect(!message.important)
        message.elapsedMs = 60_000
        #expect(message.important)
        let request = try MacInbox.request(message)
        #expect(request.content.title == "复制已完成")
        #expect(!request.content.body.contains(message.reason))
        let data = try #require(request.content.userInfo["link"] as? Data)
        #expect(try JSONDecoder().decode(MessageLink.self, from: data) == MessageLink(message))
        #expect(!String(decoding: data, as: UTF8.self).contains("Draft.txt"))
        let allowed = await MacInbox.permitted(.authorized) {
            Issue.record("已经授权，不能重复请求")
            return false
        }
        #expect(allowed)
    }
}
