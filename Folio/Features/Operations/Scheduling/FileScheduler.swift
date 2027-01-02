import Foundation
import os

actor FileScheduler {
    typealias Job = ScheduledFileJob
    let source: FolioSourceKey
    let directory: URL
    let archives: LocalArchives
    let journal: OperationJournal
    let information: FileInformation
    let active: OSAllocatedUnfairLock<Bool>
    let throttle = TransferThrottle()
    var preferences: OperationPreferences
    var jobs: [String: Job] = [:]
    var order: [String] = []
    var live: [String] = []
    var passwords: [String: String] = [:]
    var edits: [String: Data] = [:]
    var reviews: [String: DeleteReview] = [:]
    var workers: [String: Task<Void, Never>] = [:]
    var started: [String: UInt64] = [:]
    var stopping = false
    var revision: UInt64 = 1
    var watches: [String: [UUID: AsyncStream<FolioJobSnapshot>.Continuation]] = [:]
    var lastBudget: [String: TimeInterval] = [:]
    var sharedBudget: TimeInterval = 0

    func uses(_ volume: VolumeReceipt) -> Bool {
        jobs.values.contains { job in
            guard job.active || workers[job.id] != nil else { return false }
            if job.targets.values.contains(where: { volume.contains($0.path) }) { return true }
            return job.record.job.items.contains { item in
                guard item.hasSource else { return false }
                if let file = try? LocalFiles.url(item.source.address) { return volume.contains(file.path) }
                return true
            }
        }
    }

    init(source: FolioSourceKey, directory: URL, archives: LocalArchives, information: FileInformation,
         active: OSAllocatedUnfairLock<Bool>) throws {
        self.source = source
        self.directory = directory
        self.archives = archives
        self.information = information
        self.active = active
        let storage = try OperationJournal(directory: directory)
        journal = storage
        preferences = try storage.preferences()
        throttle.setGlobalLimit(preferences.limit)
        for var job in try storage.jobs() {
            guard job.record.job.summary.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
            if job.purgeExpiredBackups(in: directory) { try storage.save(job) }
            // No writes are replayed on launch. A conflict remains actionable
            // only after rechecking both the saved inputs and the existing file.
            if job.active {
                if job.state != .interrupted && (job.state != .waiting || job.requiresSession == true) {
                    job.transition(.interrupted)
                    job.record.job.summary.revision += 1
                    try storage.transaction {
                        try storage.save(job)
                        try storage.append(Self.message(job, category: .recovery))
                    }
                }
                live.append(job.id)
            }
            jobs[job.id] = job
            order.append(job.id)
        }
        let hasWork = !live.isEmpty
        active.withLock { $0 = hasWork }
    }

    func enqueue(_ intent: FileActionPlan, timing: TransferTiming = .deferred,
                 password: String = "", edit: (Data, Data)? = nil, review: DeleteReview? = nil,
                 archiveFile: URL? = nil, reversing step: FolioHistoryStep? = nil) throws -> FolioJobSnapshot {
        try Task.checkCancellation()
        guard !stopping, intent.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
        if let original = jobs.values.first(where: { $0.action.requestID == intent.requestID }) {
            guard original.action.kind == intent.kind else { throw ActionFailure.invalidResponse }
            return original.snapshot
        }
        var work = Job(action: intent, timing: timing)
        // Clipboard contents, drafts, passwords and destructive reviews live
        // in memory only. Never retry with an empty file or without encryption.
        if intent.hasInitialContent || edit != nil || !password.isEmpty || review != nil {
            work.requiresSession = true
        }
        work.action.clearInitialContent()
        work.record.job.summary = .with {
            $0.instanceID = source.instanceID
            $0.kind = intent.kind
            $0.jobID = UUID().uuidString
            $0.requestID = intent.requestID
            if let step { $0.historyStep = step }
            if intent.sources.count > DirectoryWindow.selectionLimit { $0.selectedCount = UInt64(intent.sources.count) }
        }
        work.queueEntry.jobID = work.id
        do {
            try plan(&work, version: edit?.0, review: review, archiveFile: archiveFile)
        } catch let failure as ActionFailure {
            throw failure
        } catch {
            throw ActionFailure.rejected("所选项目或目标位置已更改，请重新检查。")
        }
        work.transition(.queued)
        if intent.hasInitialContent { edits[work.id] = intent.initialContent }
        if let edit { edits[work.id] = edit.1 }
        if !password.isEmpty { passwords[work.id] = password }
        if let review { reviews[work.id] = review }
        try commit(&work)
        throttle.register(jobID: work.id, limit: work.queueEntry.jobLimit, paused: false)
        order.append(work.id)
        live.append(work.id)
        active.withLock { $0 = true }
        revision += 1
        schedule()
        return work.snapshot
    }

    static func message(_ job: Job, category: FolioMessageCategory) -> FolioJobMessage {
        .with {
            $0.job = job.record.job.summary
            $0.category = category
            $0.createdMs = Job.now
            $0.elapsedMs = UInt64(max(0, $0.createdMs - job.accepted))
            if job.record.job.hasFailure { $0.reason = job.record.job.failure }
            else if let first = job.record.job.itemFailures.first { $0.reason = first.failure }
        }
    }

    func commit(_ job: inout Job, checkpoint: Bool = true) throws {
        let previous = jobs[job.id]?.state
        job.record.job.summary.revision += 1
        if checkpoint {
            try journal.transaction {
                try journal.save(job)
                if previous != job.state {
                    let category: FolioMessageCategory?
                    switch job.state {
                    case .waiting: category = .conflict
                    case .interrupted: category = .recovery
                    case .failed: category = .exception
                    case .partial: category = job.record.job.itemFailures.isEmpty ? nil : .exception
                    case .succeeded: category = .completion
                    default: category = nil
                    }
                    if let category { try journal.append(Self.message(job, category: category)) }
                }
            }
        }
        jobs[job.id] = job
        if !job.active {
            live.removeAll { $0 == job.id }
            edits[job.id] = nil
            passwords[job.id] = nil
            reviews[job.id] = nil
            if workers[job.id] == nil { throttle.unregister(jobID: job.id) }
            revision += 1
        }
        let busy = !live.isEmpty || !workers.isEmpty
        active.withLock { $0 = busy }
        publish(job)
    }

    func publish(_ job: Job) {
        guard let subscribers = watches[job.id] else { return }
        let snapshot = job.snapshot
        for subscription in subscribers.values {
            subscription.yield(snapshot)
            if !job.record.job.isTracking { subscription.finish() }
        }
        if !job.record.job.isTracking { watches[job.id] = nil }
    }

    func stop() async throws {
        stopping = true
        throttle.setStopping(true)
        let tasks = Array(workers.values)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        do {
            for id in live {
                guard var job = jobs[id] else { continue }
                if job.state == .waiting || job.state == .interrupted {
                    // Persist a last interrupted snapshot even if a worker's
                    // own checkpoint could not be saved during cancellation.
                    try journal.save(job)
                } else {
                    job.transition(.interrupted)
                    try commit(&job)
                }
            }
        } catch {
            stopping = false
            throttle.setStopping(false)
            schedule()
            throw error
        }
    }

    func current(_ summary: FolioJobSummary) throws -> FolioJobSnapshot {
        guard let job = jobs[summary.jobID], summary.instanceID == source.instanceID,
              summary.requestID == job.action.requestID else { throw ActionFailure.rejected("找不到该任务。") }
        return job.snapshot
    }

    func lookup(_ key: ActionRequestID) throws -> FolioJobSnapshot {
        guard let job = jobs.values.first(where: { ActionRequestID($0.record.job.summary) == key })
        else { throw ActionFailure.rejected("暂未查到该任务。") }
        return job.snapshot
    }

    var clearedJobIDs: Set<String> {
        let removed = preferences.removedJobIDs ?? []
        guard let history = preferences.clearedHistory,
              let end = order.lastIndex(of: history.through) else { return removed }
        return removed.union(Set(order[...end]).subtracting(history.active))
    }

    func removeJobHistory(_ summary: FolioJobSummary) throws -> Set<String> {
        let job = try current(summary)
        guard !job.isActive else { throw ActionFailure.rejected("尚未结束的任务不能移除。") }
        let id = job.summary.jobID
        if clearedJobIDs.contains(id) { return clearedJobIDs }
        var updated = preferences
        updated.removedJobIDs = (updated.removedJobIDs ?? []).union([id])
        try journal.save(updated)
        preferences = updated
        return clearedJobIDs
    }

    func clearJobHistory() throws -> Set<String> {
        guard let last = order.last else { return [] }
        var updated = preferences
        updated.clearedHistory = .init(through: last, active: Set(live))
        updated.removedJobIDs = nil
        try journal.save(updated)
        preferences = updated
        return clearedJobIDs
    }

    func list(activeOnly: Bool) -> [FolioJobSummary] {
        (activeOnly ? live : order).reversed().compactMap { jobs[$0]?.record.job.summary }
    }

    func updates(_ summary: FolioJobSummary) throws -> AsyncStream<FolioJobSnapshot> {
        let first = try current(summary)
        let id = summary.jobID
        let key = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: FolioJobSnapshot.self, bufferingPolicy: .bufferingNewest(16))
        continuation.yield(first)
        if first.isTracking {
            watches[id, default: [:]][key] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.stopWatch(id, key: key) }
            }
        } else { continuation.finish() }
        return stream
    }

    private func stopWatch(_ id: String, key: UUID) { watches[id]?[key] = nil }

    func messages(_ query: MessageQuery) throws -> FolioMessagePage {
        guard query.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
        return try journal.messages(query)
    }

    func update(_ change: MessageEdit) throws {
        guard change.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
        try journal.transaction {
            for var message in try journal.messages() {
                switch change.scope {
                case .messageID(let id): guard message.id == id else { continue }
                case .throughID(let end):
                    guard message.id <= end, change.category == .all || change.category == message.category else { continue }
                case nil: throw ActionFailure.invalidResponse
                }
                switch change.operation {
                case .clear: try journal.clear(message.id)
                case .markRead, .markUnread:
                    message.isRead = change.operation == .markRead
                    try journal.modify(message)
                default: throw ActionFailure.invalidResponse
                }
            }
        }
    }

    func control(_ command: FolioJobControl, job previous: FolioJobSnapshot) throws -> FolioJobSnapshot {
        let id = previous.summary.jobID
        guard var job = jobs[id], previous.summary.instanceID == source.instanceID,
              previous.summary.requestID == job.action.requestID, previous.controls.contains(command),
              job.record.job.controls.contains(command) else { throw ActionFailure.rejected("任务状态已变化。") }
        switch command {
        case .pause:
            job.transition(.paused)
            throttle.setPaused(true, for: id)
        case .resume:
            throttle.setPaused(false, for: id)
            job.transition(workers[id] == nil ? .queued : .running)
        case .cancel:
            throttle.setCancelled(true, for: id)
            workers[id]?.cancel()
            job.transition(.cancelled)
        case .retryFailed:
            let failed = job.record.job.itemFailures.filter { !$0.hasOutput }
            var retry = job.action
            retry.requestID = "retry-" + id
            if retry.relativePaths.isEmpty {
                retry.sources = failed.compactMap { $0.hasSource ? $0.source : nil }
            } else {
                retry.relativePaths = failed.map { retry.relativePaths[Int($0.index)] }
            }
            let child = try enqueue(retry, timing: job.timing)
            job.record.job.controls = []
            try journal.save(job)
            jobs[id] = job
            return child
        default: throw ActionFailure.invalidResponse
        }
        try commit(&job)
        revision += 1
        schedule()
        return job.snapshot
    }

    func queue(_ change: FolioQueueChange?) throws -> FolioQueueSnapshot {
        if let change {
            guard change.instanceID == source.instanceID, change.version == revision, let edit = change.edit else {
                throw ActionFailure.rejected("队列已变化，请核对后重试。")
            }
            let id = change.jobID
            switch edit {
            case .parallelism(let count):
                guard count <= 32 else { throw ActionFailure.invalidResponse }
                preferences.parallelism = count
            case .manual(let value): preferences.manual = value
            case .globalLimit(let limit):
                preferences.limit = limit
                sharedBudget = 0
                throttle.setGlobalLimit(limit)
            case .priority(let level):
                guard live.contains(id) else { throw ActionFailure.invalidResponse }
                jobs[id]?.queueEntry.priority = level
            case .jobLimit(let limit):
                guard live.contains(id) else { throw ActionFailure.invalidResponse }
                jobs[id]?.queueEntry.jobLimit = limit
                lastBudget[id] = nil
                throttle.setJobLimit(limit, for: id)
            case .swap(let other):
                guard let left = live.firstIndex(of: id), let right = live.firstIndex(of: other),
                      jobs[id]?.queueEntry.priority == jobs[other]?.queueEntry.priority else {
                    throw ActionFailure.invalidResponse
                }
                live.swapAt(left, right)
            }
            try journal.save(preferences)
            revision += 1
            schedule()
        }
        var snapshot = FolioQueueSnapshot()
        snapshot.version = revision
        snapshot.instanceID = source.instanceID
        snapshot.globalLimit = preferences.limit
        snapshot.parallelism = preferences.parallelism
        snapshot.manual = preferences.manual
        for id in live {
            guard let job = jobs[id] else { continue }
            var item = job.queueEntry
            let summary = job.record.job.summary
            item.bytesDone = summary.bytesDone
            if let start = started[id] { item.activeMicros += (DispatchTime.now().uptimeNanoseconds - start) / 1000 }
            if summary.hasBytesTotal {
                item.remainingBytes = summary.bytesTotal - min(item.bytesDone, summary.bytesTotal)
                if item.bytesDone > 0 {
                    item.remainingSeconds = UInt64(ceil(Double(item.remainingBytes) * Double(item.activeMicros) / Double(item.bytesDone) / 1e6))
                }
            }
            snapshot.entries.append(item)
        }
        return snapshot
    }

    /// Reserve only a small chunk at a time. A changed rate or cancellation
    /// takes effect even while a one-byte-per-second transfer is waiting.
    func allowance(_ id: String, maximum: Int) async throws -> Int {
        while true {
            try Task.checkCancellation()
            guard let job = jobs[id], !stopping, job.active else { throw CancellationError() }
            if job.state == .paused {
                try await Task.sleep(for: .milliseconds(40))
                continue
            }
            let now = ProcessInfo.processInfo.systemUptime
            let global = preferences.limit
            let individual = job.queueEntry.jobLimit
            let next = max(global > 0 ? sharedBudget : 0, individual > 0 ? lastBudget[id, default: 0] : 0)
            if next > now {
                try await Task.sleep(for: .seconds(min(0.05, next - now)))
                continue
            }
            var n = maximum
            for rate in [individual, global] where rate > 0 { n = min(n, max(1, Int(rate / 20))) }
            if global > 0 { sharedBudget = now + Double(n) / Double(global) }
            if individual > 0 { lastBudget[id] = now + Double(n) / Double(individual) }
            return n
        }
    }

    private func blocks(_ other: Job, _ candidate: Job) -> Bool {
        let lhs = other.reservations
        let rhs = candidate.reservations
        return lhs.contains { a in rhs.contains { b in
            (a.write || b.write) && (a.path == b.path || a.path.hasPrefix(b.path + "/") || b.path.hasPrefix(a.path + "/"))
        }}
    }

    func schedule() {
        guard !stopping else { return }
        let ranks = jobs.mapValues { job in
            switch job.queueEntry.priority {
            case .immediate: return 0
            case .high: return 1
            case .background: return 3
            default: return 2
            }
        }
        live.sort { ranks[$0, default: 2] < ranks[$1, default: 2] }
        let capacity = preferences.parallelism == 0 ? 3 : Int(preferences.parallelism)
        for id in live {
            guard var job = jobs[id], job.state == .queued, workers[id] == nil else { continue }
            job.queueEntry.blockerID = ""
            if preferences.manual && job.queueEntry.priority != .immediate {
                job.queueEntry.phase = .manual
            } else if workers.count >= capacity {
                job.queueEntry.phase = .capacity
            } else if let blocker = workers.keys.compactMap({ jobs[$0] }).first(where: { blocks($0, job) }) {
                job.queueEntry.phase = .locked
                job.queueEntry.blockerID = blocker.id
            } else {
                job.queueEntry.phase = .executing
                throttle.register(jobID: id, limit: job.queueEntry.jobLimit, paused: false)
                started[id] = DispatchTime.now().uptimeNanoseconds
                workers[id] = Task { await self.run(id) }
            }
            jobs[id] = job
        }
    }
}

extension ScheduledFileJob {
    var reservations: [(path: String, write: Bool)] {
        let modifying = ![.createArchive, .copy, .createSymlink].contains(kind)
        var paths = action.sources.map { ($0.address.jobPath, modifying) }
        paths += targets.values.map { ($0.path, true) }
        return paths
    }
}
