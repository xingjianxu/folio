import Foundation
import os

/// Cached snapshot payload for active jobs so high-frequency progress callbacks
/// update only the affected `CopyTarget` entry in O(1) without rescanning `job.items`.
struct JobSnapshotCache {
    var copyTargets: [CopyTarget] = []
    var targetPositions: [Int: Int] = [:]
    var compactItems: [FolioJobItemResult]?
    var tracksCopyTargets: Bool
    var compactsItems: Bool

    static func build(for job: ScheduledFileJob) -> JobSnapshotCache {
        let collectCopyTargets = job.kind == .copy && job.state != .cancelled && job.state != .succeeded
        let compact = job.record.job.summary.selectedCount > 1 && job.action.archiveOptions.quickZIP != true
        var cache = JobSnapshotCache(tracksCopyTargets: collectCopyTargets, compactsItems: compact)
        if !collectCopyTargets && !compact {
            return cache
        }
        var filteredItems: [FolioJobItemResult] = []
        var failures = 0
        var warnings = 0
        let isActive = job.active
        let jobState = job.state
        let verification = job.record.job.summary.verification

        for item in job.record.job.items {
            if collectCopyTargets {
                let index = Int(item.index)
                if let target = job.targets[index],
                   let copyTarget = ScheduledFileJob.makeCopyTarget(
                       item: item,
                       target: target,
                       isDirectory: job.sources[index]?.address.local.kind == .directory,
                       jobState: jobState,
                       isActive: isActive,
                       verification: verification,
                       hasExisting: job.existing[index] != nil
                   ) {
                    cache.targetPositions[index] = cache.copyTargets.count
                    cache.copyTargets.append(copyTarget)
                }
            }
            if compact {
                if item.hasConflict {
                    filteredItems.append(item)
                } else if item.didFail {
                    failures += 1
                    if failures <= 32 { filteredItems.append(item) }
                } else if item.permissionsNotPreserved {
                    warnings += 1
                    if warnings <= 32 { filteredItems.append(item) }
                }
            }
        }
        if compact {
            cache.compactItems = filteredItems
        }
        return cache
    }

    mutating func updateProgress(for job: ScheduledFileJob, index: Int) -> FolioJobSnapshot {
        var snapshot = job.record.job
        if tracksCopyTargets {
            if let pos = targetPositions[index],
               job.record.job.items.indices.contains(index),
               let target = job.targets[index],
               let updated = ScheduledFileJob.makeCopyTarget(
                   item: job.record.job.items[index],
                   target: target,
                   isDirectory: job.sources[index]?.address.local.kind == .directory,
                   jobState: job.state,
                   isActive: job.active,
                   verification: job.record.job.summary.verification,
                   hasExisting: job.existing[index] != nil
               ) {
                copyTargets[pos] = updated
            }
            snapshot.copyTargets = copyTargets.isEmpty ? nil : copyTargets
        }
        if compactsItems, let compactItems {
            snapshot.items = compactItems
        }
        return snapshot
    }

    func snapshot(for job: ScheduledFileJob) -> FolioJobSnapshot {
        var snapshot = job.record.job
        if tracksCopyTargets {
            snapshot.copyTargets = copyTargets.isEmpty ? nil : copyTargets
        }
        if compactsItems, let compactItems {
            snapshot.items = compactItems
        }
        return snapshot
    }
}

actor FileScheduler {
    typealias Job = ScheduledFileJob
    static let deltaFlushBatchLimit = 32
    static let deltaFlushInterval: TimeInterval = 0.15

    let source: FolioSourceKey
    let directory: URL
    let archives: LocalArchives
    let journal: OperationJournal
    let information: FileInformation
    let active: OSAllocatedUnfairLock<Bool>
    let throttle = TransferThrottle()
    let trashStore: TrashStore
    let historyVerifier: HistoryVerifier
    let messageStore: MessageStore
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
    var snapshotCaches: [String: JobSnapshotCache] = [:]
    var pendingDeltas: [String: [Int: JobItemDelta]] = [:]
    var lastDeltaFlush: [String: TimeInterval] = [:]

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
         active: OSAllocatedUnfairLock<Bool>,
         historyLimit: Int? = OperationJournal.defaultStartupHistoryLimit) throws {
        self.source = source
        self.directory = directory
        self.archives = archives
        self.information = information
        self.active = active
        let storage = try OperationJournal(directory: directory)
        journal = storage
        trashStore = TrashStore(directory: directory, source: source)
        historyVerifier = HistoryVerifier(directory: directory, source: source)
        messageStore = MessageStore(journal: storage, source: source)
        preferences = try storage.preferences()
        throttle.setGlobalLimit(preferences.limit)
        for var job in try storage.jobs(historyLimit: historyLimit) {
            guard job.record.job.summary.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
            if HistoryVerifier.purgeExpiredBackups(in: directory, job: &job) { try storage.save(job) }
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
                 archiveFile: URL? = nil, reversing step: FolioHistoryStep? = nil) async throws -> FolioJobSnapshot {
        try Task.checkCancellation()
        guard !stopping, intent.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
        if let original = jobs.values.first(where: { $0.action.requestID == intent.requestID }) {
            guard original.action.kind == intent.kind else { throw ActionFailure.invalidResponse }
            return original.snapshot
        }
        var draft = Job(action: intent, timing: timing)
        // Clipboard contents, drafts, passwords and destructive reviews live
        // in memory only. Never retry with an empty file or without encryption.
        if intent.hasInitialContent || edit != nil || !password.isEmpty || review != nil {
            draft.requiresSession = true
        }
        draft.action.clearInitialContent()
        draft.record.job.summary = .with {
            $0.instanceID = source.instanceID
            $0.kind = intent.kind
            $0.jobID = UUID().uuidString
            $0.requestID = intent.requestID
            if let step { $0.historyStep = step }
            if intent.sources.count > DirectoryWindow.selectionLimit { $0.selectedCount = UInt64(intent.sources.count) }
        }
        draft.queueEntry.jobID = draft.id

        let knownOrigins: [FolioActionSource: URL] = intent.kind == .restore ? knownTrashOriginURLs() : [:]
        let currentSource = source
        let currentTrashStore = trashStore
        let editVersion = edit?.0
        var work: Job
        do {
            work = try await BlockingIO.run(queue: .transfer) { [draft] in
                var planned = draft
                try FilePlanner.plan(
                    &planned,
                    source: currentSource,
                    trashStore: currentTrashStore,
                    knownOrigins: knownOrigins,
                    version: editVersion,
                    review: review,
                    archiveFile: archiveFile
                )
                return planned
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as ActionFailure {
            throw failure
        } catch {
            throw ActionFailure.rejected("所选项目或目标位置已更改，请重新检查。")
        }

        try Task.checkCancellation()
        guard !stopping else { throw ActionFailure.invalidResponse }
        if let original = jobs.values.first(where: { $0.action.requestID == intent.requestID }) {
            guard original.action.kind == intent.kind else { throw ActionFailure.invalidResponse }
            return original.snapshot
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
        MessageStore.makeMessage(job, category: category)
    }

    func flushDeltas(for id: String? = nil) throws {
        let targets: [String]
        if let id {
            targets = pendingDeltas[id]?.isEmpty == false ? [id] : []
        } else {
            targets = pendingDeltas.keys.filter { pendingDeltas[$0]?.isEmpty == false }
        }
        guard !targets.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        try journal.transaction {
            for jobID in targets {
                guard let deltas = pendingDeltas[jobID], !deltas.isEmpty else { continue }
                let sorted = deltas.keys.sorted().compactMap { deltas[$0] }
                try journal.saveItemDeltas(sorted, for: jobID)
            }
        }
        for jobID in targets {
            pendingDeltas[jobID] = nil
            lastDeltaFlush[jobID] = now
        }
    }

    func commitItemDelta(_ job: inout Job, index: Int, immediate: Bool = false) throws {
        job.record.job.summary.revision += 1
        jobs[job.id] = job
        pendingDeltas[job.id, default: [:]][index] = job.itemDelta(at: index)
        let now = ProcessInfo.processInfo.systemUptime
        let count = pendingDeltas[job.id]?.count ?? 0
        let lastFlush = lastDeltaFlush[job.id] ?? 0
        if immediate || count >= Self.deltaFlushBatchLimit || now - lastFlush >= Self.deltaFlushInterval {
            try flushDeltas(for: job.id)
        }
        snapshotCaches[job.id] = nil
        publish(job)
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
            pendingDeltas[job.id] = nil
            lastDeltaFlush[job.id] = ProcessInfo.processInfo.systemUptime
        }
        jobs[job.id] = job
        if !job.active {
            live.removeAll { $0 == job.id }
            edits[job.id] = nil
            passwords[job.id] = nil
            reviews[job.id] = nil
            snapshotCaches[job.id] = nil
            pendingDeltas[job.id] = nil
            lastDeltaFlush[job.id] = nil
            if workers[job.id] == nil { throttle.unregister(jobID: job.id) }
            revision += 1
        } else {
            snapshotCaches[job.id] = nil
        }
        let busy = !live.isEmpty || !workers.isEmpty
        active.withLock { $0 = busy }
        publish(job)
    }

    func publish(_ job: Job) {
        guard let subscribers = watches[job.id], !subscribers.isEmpty else { return }
        let snapshot: FolioJobSnapshot
        if job.active {
            let cache = JobSnapshotCache.build(for: job)
            snapshotCaches[job.id] = cache
            snapshot = cache.snapshot(for: job)
        } else {
            snapshot = job.snapshot
        }
        for subscription in subscribers.values {
            subscription.yield(snapshot)
            if !job.record.job.isTracking { subscription.finish() }
        }
        if !job.record.job.isTracking {
            watches[job.id] = nil
            snapshotCaches[job.id] = nil
        }
    }

    func publishProgress(_ job: Job, updatedIndex: Int) {
        guard let subscribers = watches[job.id], !subscribers.isEmpty else { return }
        var cache = snapshotCaches[job.id] ?? JobSnapshotCache.build(for: job)
        let snapshot = cache.updateProgress(for: job, index: updatedIndex)
        snapshotCaches[job.id] = cache
        for subscription in subscribers.values {
            subscription.yield(snapshot)
            if !job.record.job.isTracking { subscription.finish() }
        }
        if !job.record.job.isTracking {
            watches[job.id] = nil
            snapshotCaches[job.id] = nil
        }
    }

    func stop() async throws {
        stopping = true
        throttle.setStopping(true)
        let tasks = Array(workers.values)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        do {
            try flushDeltas()
            for id in live {
                guard var job = jobs[id] else { continue }
                if job.state == .waiting || job.state == .interrupted {
                    // Persist a last interrupted snapshot even if a worker's
                    // own checkpoint could not be saved during cancellation.
                    try journal.save(job)
                    pendingDeltas[id] = nil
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
        guard summary.instanceID == source.instanceID else { throw ActionFailure.rejected("找不到该任务。") }
        if let job = jobs[summary.jobID] {
            guard summary.requestID == job.action.requestID else { throw ActionFailure.rejected("找不到该任务。") }
            return job.snapshot
        }
        if let stored = try journal.job(id: summary.jobID),
           stored.record.job.summary.instanceID == source.instanceID,
           summary.requestID == stored.action.requestID {
            return stored.snapshot
        }
        throw ActionFailure.rejected("找不到该任务。")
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

    private func stopWatch(_ id: String, key: UUID) {
        watches[id]?[key] = nil
        if watches[id]?.isEmpty == true {
            watches[id] = nil
            snapshotCaches[id] = nil
        }
    }

    func messages(_ query: MessageQuery) throws -> FolioMessagePage {
        try messageStore.list(query)
    }

    func update(_ change: MessageEdit) throws {
        try messageStore.update(change)
    }

    func control(_ command: FolioJobControl, job previous: FolioJobSnapshot) async throws -> FolioJobSnapshot {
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
            let child = try await enqueue(retry, timing: job.timing)
            if var latest = jobs[id] {
                latest.record.job.controls = []
                try journal.save(latest)
                pendingDeltas[id] = nil
                jobs[id] = latest
            }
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
                throttle.setGlobalLimit(limit)
            case .priority(let level):
                guard live.contains(id) else { throw ActionFailure.invalidResponse }
                jobs[id]?.queueEntry.priority = level
            case .jobLimit(let limit):
                guard live.contains(id) else { throw ActionFailure.invalidResponse }
                jobs[id]?.queueEntry.jobLimit = limit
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
