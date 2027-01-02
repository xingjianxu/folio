import Foundation
import os
import SQLite3
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FileSchedulerTests {
    private func makeFixture() throws -> (root: URL, data: URL, context: FolioContext, source: LocalDirectorySource) {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "fs-\(UUID().uuidString.prefix(8))")
        let work = root.appending(path: "work")
        let data = root.appending(path: "data")
        try files.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try files.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let context = FolioContext(dataDirectory: data, initialDirectory: work)
        let source = LocalDirectorySource(context: context)
        return (work, data, context, source)
    }

    private func stagingEntries(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            $0.hasPrefix(".folio-") || $0.hasPrefix("._.folio-")
        }
    }

    @Test func thousandSmallFilesCopyMoveAndVerifyHaveNoStagingLeaksAndPreserveUndo() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root.deletingLastPathComponent()) }
        let files = FileManager.default
        let srcDir = fixture.root.appending(path: "src")
        let copyOut = fixture.root.appending(path: "copyOut")
        let moveOut = fixture.root.appending(path: "moveOut")
        let verifyOut = fixture.root.appending(path: "verifyOut")
        for dir in [srcDir, copyOut, moveOut, verifyOut] {
            try files.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        let payload = Data(repeating: 0x4B, count: 64)
        for index in 0..<1000 {
            try payload.write(to: srcDir.appending(path: "f-\(index).txt"))
        }

        let copyLoc = try LocalFiles.resource(at: copyOut, source: fixture.context.source).transferLocation
        let moveLoc = try LocalFiles.resource(at: moveOut, source: fixture.context.source).transferLocation
        let verifyLoc = try LocalFiles.resource(at: verifyOut, source: fixture.context.source).transferLocation

        // Directory listing paginates at 128 items; construct all 1,000 BrowserItems directly.
        let items: [BrowserItem] = try (0..<1000).map { index in
            var entry = FolioDirectoryEntry()
            entry.resource = try LocalFiles.resource(at: srcDir.appending(path: "f-\(index).txt"), source: fixture.context.source)
            return LocalDirectorySource.item(entry)
        }
        try #require(items.count == 1000)

        let copyJob = try await fixture.source.actions.submit(.copy(items, to: copyLoc))
        let copyDone = try await fixture.source.actions.watch(copyJob.summary)
        #expect(copyDone.summary.state == .succeeded)
        #expect(try files.contentsOfDirectory(atPath: copyOut.path).count == 1000)
        #expect(try stagingEntries(in: copyOut).isEmpty)

        let copyHistory = try #require(try await fixture.source.actions.history().first)
        let copyChecks = try await fixture.source.actions.historyChecks(copyHistory)
        #expect(copyChecks.count == 1000)
        #expect(copyChecks.allSatisfy { $0.reason == .available })

        let verifyItems = Array(items.prefix(100))
        let verifyJob = try await fixture.source.actions.submit(.copy(verifyItems, to: verifyLoc, verify: true))
        let verifyDone = try await fixture.source.actions.watch(verifyJob.summary)
        #expect(verifyDone.summary.state == .succeeded)
        #expect(try files.contentsOfDirectory(atPath: verifyOut.path).count == 100)
        #expect(try stagingEntries(in: verifyOut).isEmpty)

        let moveJob = try await fixture.source.actions.submit(.move(items, to: moveLoc))
        let moveDone = try await fixture.source.actions.watch(moveJob.summary)
        #expect(moveDone.summary.state == .succeeded)
        #expect(try files.contentsOfDirectory(atPath: srcDir.path).isEmpty)
        #expect(try files.contentsOfDirectory(atPath: moveOut.path).count == 1000)
        #expect(try stagingEntries(in: moveOut).isEmpty)

        let moveHistory = try #require(try await fixture.source.actions.history().first)
        let moveChecks = try await fixture.source.actions.historyChecks(moveHistory)
        #expect(moveChecks.count == 1000)
        #expect(moveChecks.allSatisfy { $0.reason == .available })

        // Confirm finished jobs leave zero unmerged rows in job_items.
        var db: OpaquePointer?
        let dbPath = fixture.data.appending(path: "operations.sqlite3").path
        try #require(sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, "SELECT count(*) FROM job_items", -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_step(stmt) == SQLITE_ROW)
        #expect(sqlite3_column_int64(stmt, 0) == 0)
    }

    @Test func progressReportingStaysNearTenHertzWithoutByteStorm() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root.deletingLastPathComponent()) }
        let input = fixture.root.appending(path: "large.bin")
        let output = fixture.root.appending(path: "large-copy.bin")
        // 32 MiB throttled to 64 MiB/s => ~0.5s copyfile duration.
        // Old byte-threshold rule (`|| 4 MiB`) would force 8+ extra callbacks regardless of time;
        // pure 10 Hz throttling emits start + ~5 ticks + forced end.
        let totalSize = 32 * 1024 * 1024
        try Data(repeating: 0x2A, count: totalSize).write(to: input)

        var plan = FileActionPlan()
        plan.requestID = UUID().uuidString
        plan.kind = .copy
        var job = ScheduledFileJob(action: plan, timing: .deferred)
        job.record.job.summary.jobID = UUID().uuidString
        job.record.job.items = [FolioJobItemResult()]

        let throttle = TransferThrottle()
        throttle.register(jobID: job.id, limit: 64 * 1024 * 1024, paused: false)
        let copySamples = OSAllocatedUnfairLock<[UInt64]>(initialState: [])
        let verifySamples = OSAllocatedUnfairLock<[UInt64]>(initialState: [])

        let start = ProcessInfo.processInfo.systemUptime
        let result = try await FileTransfer.copy(
            input,
            to: output,
            job: job,
            index: 0,
            throttle: throttle,
            verify: true,
            onProgress: { bytes in copySamples.withLock { $0.append(bytes) } },
            onVerifyProgress: { bytes in verifySamples.withLock { $0.append(bytes) } }
        )
        let elapsed = max(0.2, ProcessInfo.processInfo.systemUptime - start)
        #expect(result.preserved)

        let reportedCopy = copySamples.withLock { $0 }
        let reportedVerify = verifySamples.withLock { $0 }
        #expect(reportedCopy.last == UInt64(totalSize))
        #expect(reportedVerify.last == UInt64(totalSize))
        let maxExpectedPerStream = max(8, Int(elapsed * 14) + 3)
        #expect(reportedCopy.count <= maxExpectedPerStream, "copy callbacks=\(reportedCopy.count) elapsed=\(elapsed)")
        #expect(reportedVerify.count <= maxExpectedPerStream, "verify callbacks=\(reportedVerify.count) elapsed=\(elapsed)")
    }

    @Test func pauseResumeAndCancelRespondWithinMilliseconds() async throws {
        let throttle = TransferThrottle()
        let jobID = "throttle-test"
        throttle.register(jobID: jobID, limit: 0, paused: true)

        // 1. Async waitUntilActive wakes immediately on resume.
        let waiter = Task {
            try await throttle.waitUntilActive(jobID: jobID)
        }
        try await Task.sleep(for: .milliseconds(25))
        let resumeStart = ProcessInfo.processInfo.systemUptime
        throttle.setPaused(false, for: jobID)
        try await waiter.value
        let resumeElapsed = ProcessInfo.processInfo.systemUptime - resumeStart
        #expect(resumeElapsed < 0.05)

        // 2. Async waitUntilActive wakes immediately on cancel.
        throttle.setPaused(true, for: jobID)
        let cancelWaiter = Task {
            try await throttle.waitUntilActive(jobID: jobID)
        }
        try await Task.sleep(for: .milliseconds(25))
        let cancelStart = ProcessInfo.processInfo.systemUptime
        throttle.setCancelled(true, for: jobID)
        await #expect(throws: CancellationError.self) {
            try await cancelWaiter.value
        }
        let cancelElapsed = ProcessInfo.processInfo.systemUptime - cancelStart
        #expect(cancelElapsed < 0.05)

        // 3. Blocking NSCondition wait wakes immediately on resume/cancel.
        let syncID = "sync-throttle"
        throttle.register(jobID: syncID, limit: 0, paused: true)
        let wokeAt = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let ok = throttle.wait(jobID: syncID, bytes: 0, isTaskCancelled: { false })
            if ok { wokeAt.withLock { $0 = ProcessInfo.processInfo.systemUptime } }
            finished.signal()
        }
        try await Task.sleep(for: .milliseconds(25))
        let trigger = ProcessInfo.processInfo.systemUptime
        throttle.setPaused(false, for: syncID)
        let waitResult = await BlockingIO.run(queue: .transfer) {
            finished.wait(timeout: .now() + 1)
        }
        #expect(waitResult == .success)
        let syncWake = try #require(wokeAt.withLock { $0 })
        #expect(syncWake - trigger < 0.05)
    }

    @Test func journalIncrementalDeltasBoundedStartupAndDirectSQLMessages() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "oj-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = try OperationJournal(directory: root)

        // Verify PRAGMA synchronous = NORMAL (1).
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(root.appending(path: "operations.sqlite3").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var syncStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, "PRAGMA synchronous", -1, &syncStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(syncStmt) }
        try #require(sqlite3_step(syncStmt) == SQLITE_ROW)
        #expect(sqlite3_column_int(syncStmt, 0) == 1)

        // Build 8 finished jobs and 2 active jobs; verify incremental deltas overlay & clear on full save.
        func makeJob(id: String, state: FolioJobState, itemCount: Int = 4) -> ScheduledFileJob {
            var plan = FileActionPlan()
            plan.instanceID = "inst"
            plan.requestID = "req-\(id)"
            plan.kind = .copy
            var job = ScheduledFileJob(action: plan, timing: .deferred)
            job.record.job.summary = .with {
                $0.instanceID = "inst"
                $0.jobID = id
                $0.requestID = "req-\(id)"
                $0.kind = .copy
                $0.state = state
                $0.revision = 1
            }
            job.record.job.items = (0..<itemCount).map { idx in
                var item = FolioJobItemResult()
                item.index = UInt64(idx)
                item.state = state == .succeeded ? .completed : .pending
                item.bytesTotal = 100
                return item
            }
            return job
        }

        for index in 0..<8 {
            try journal.save(makeJob(id: "done-\(index)", state: .succeeded))
        }
        var active0 = makeJob(id: "active-0", state: .running)
        try journal.save(active0)
        try journal.save(makeJob(id: "active-1", state: .waiting))

        active0.record.job.items[1].state = .completed
        active0.record.job.items[1].bytesDone = 100
        active0.record.job.summary.bytesDone = 100
        active0.record.job.summary.revision = 7
        try journal.saveItemDeltas([active0.itemDelta(at: 1)], for: active0.id)

        let bounded = try journal.jobs(historyLimit: 5)
        #expect(bounded.count == 7)
        let boundedIDs = Set(bounded.map(\.id))
        #expect(boundedIDs.contains("active-0"))
        #expect(boundedIDs.contains("active-1"))
        #expect(boundedIDs.contains("done-7"))
        #expect(!boundedIDs.contains("done-0"))

        let reloadedActive = try #require(bounded.first { $0.id == "active-0" })
        #expect(reloadedActive.record.job.items[1].state == .completed)
        #expect(reloadedActive.record.job.summary.bytesDone == 100)
        #expect(reloadedActive.record.job.summary.revision == 7)

        let older = try journal.job(id: "done-0")
        #expect(older?.id == "done-0")

        // Saving full job clears job_items deltas.
        try journal.save(active0)
        var countStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, "SELECT count(*) FROM job_items WHERE job_id='active-0'", -1, &countStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(countStmt) }
        try #require(sqlite3_step(countStmt) == SQLITE_ROW)
        #expect(sqlite3_column_int64(countStmt, 0) == 0)

        // Direct SQL message mutations.
        let categories: [FolioMessageCategory] = [.conflict, .completion, .exception, .conflict, .completion, .recovery]
        for (i, category) in categories.enumerated() {
            var msg = FolioJobMessage()
            msg.category = category
            msg.reason = "m-\(i)"
            msg.job.instanceID = "inst"
            msg.job.jobID = "j-\(i)"
            try journal.append(msg)
        }
        var page = try journal.messages(MessageQuery(instanceID: "inst"))
        #expect(page.unreadCount == 6)
        #expect(page.messages.count == 6)

        let newest = try #require(page.messages.first)
        var readOne = MessageEdit()
        readOne.instanceID = "inst"
        readOne.operation = .markRead
        readOne.scope = .messageID(newest.id)
        try journal.updateMessages(readOne)
        page = try journal.messages(MessageQuery(instanceID: "inst"))
        #expect(page.unreadCount == 5)
        #expect(page.messages.first?.isRead == true)

        var readConflicts = MessageEdit()
        readConflicts.instanceID = "inst"
        readConflicts.operation = .markRead
        readConflicts.category = .conflict
        readConflicts.scope = .throughID(newest.id)
        try journal.updateMessages(readConflicts)
        page = try journal.messages(MessageQuery(instanceID: "inst"))
        #expect(page.unreadCount == 3)

        var clearCompletions = MessageEdit()
        clearCompletions.instanceID = "inst"
        clearCompletions.operation = .clear
        clearCompletions.category = .completion
        clearCompletions.scope = .throughID(newest.id)
        try journal.updateMessages(clearCompletions)
        page = try journal.messages(MessageQuery(instanceID: "inst"))
        #expect(page.messages.count == 4)
        #expect(page.messages.allSatisfy { $0.category != .completion })
    }
}
