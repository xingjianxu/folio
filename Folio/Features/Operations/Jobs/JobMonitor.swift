import Foundation
import Observation

/// Window-scoped subscriptions. The app keeps jobs running after the last window closes.
@MainActor @Observable
final class JobMonitor {
    private(set) var jobs: [FolioJobSnapshot] = []
    private(set) var errorMessage: String?
    private(set) var resolving: Set<String> = []
    private(set) var source: LocalDirectorySource?
    let queue = JobQueue()
    var hidesCompleted = true

    private(set) var subscriptionGeneration = 0
    private var instance: String?
    private let recentLimit = 10
    @ObservationIgnored private var subscriptions: [String: Task<Void, Never>] = [:]

    var panelJobs: [FolioJobSnapshot] {
        guard let cleared = source?.actions.clearedJobIDs, !cleared.isEmpty else { return jobs }
        return jobs.filter { !cleared.contains($0.summary.jobID) }
    }

    var visibleJobs: [FolioJobSnapshot] {
        hidesCompleted ? panelJobs.filter { $0.isActive || $0.needsAttention } : panelJobs
    }

    var canClearHistory: Bool {
        source != nil && panelJobs.contains { !$0.isActive }
    }

    func clearHistory() async {
        guard canClearHistory, let source else { return }
        do {
            try await source.actions.clearJobHistory()
        } catch {
            if self.source === source { errorMessage = error.localizedDescription }
        }
    }

    func removeHistory(_ job: FolioJobSnapshot) async {
        let id = job.summary.jobID
        guard !job.isActive, let source, !resolving.contains(id) else { return }
        resolving.insert(id)
        defer { if self.source === source { resolving.remove(id) } }
        errorMessage = nil
        do {
            try await source.actions.removeJobHistory(job.summary)
        } catch {
            if self.source === source { errorMessage = error.localizedDescription }
        }
    }

    func disconnect() {
        subscriptionGeneration += 1
        queue.bind(nil)
        source = nil
        for subscription in subscriptions.values { subscription.cancel() }
        subscriptions.removeAll()
        resolving.removeAll()
    }

    /// The inbox tracks only the opened job, including older results outside the recent list.
    func focus(_ current: FolioJobSnapshot, on localFiles: LocalDirectorySource) {
        disconnect()
        jobs.removeAll()
        instance = localFiles.context.source.instanceID
        source = localFiles
        queue.bind(localFiles.actions)
        submitted(current)
    }

    func connect(_ localFiles: LocalDirectorySource?) async {
        guard !Task.isCancelled else { return }
        disconnect()
        guard let localFiles else { return }
        let id = localFiles.context.instanceID
        if instance != id {
            jobs.removeAll()
            instance = id
        }
        source = localFiles
        queue.bind(localFiles.actions)
        // A known job may have finished while hidden and no longer appear in the active list.
        for job in jobs where job.isActive {
            subscribe(job.summary, on: localFiles)
        }
        await refresh(activeOnly: true)
    }

    func refresh(activeOnly: Bool = false) async {
        guard let source else { return }
        errorMessage = nil
        do {
            let summaries = try await source.actions.listJobs(activeOnly: activeOnly)
            guard !Task.isCancelled, self.source === source else { return }
            // Start all watches before fetching history. A slow detail read must
            // not delay another job's conflict or completion.
            for summary in summaries where summary.tracksUpdates {
                subscribe(summary, on: source)
            }
            // Interrupted jobs need review even when newer results fill the history limit.
            let interrupted = summaries.filter { $0.state == .interrupted }
            let cleared = source.actions.clearedJobIDs ?? []
            let results = summaries.lazy.filter {
                !$0.tracksUpdates && $0.state != .interrupted && !cleared.contains($0.jobID)
            }
            // Keep live subscriptions immediate. Publish history in one actor turn
            // so each completed detail read does not push the visible rows down.
            var history: [(Int, FolioJobSnapshot)] = []
            defer {
                // A later failed detail must not conceal an earlier recovery.
                if !Task.isCancelled, self.source === source {
                    for (position, job) in history { merge(job, at: position) }
                }
            }
            for (position, summary) in (interrupted + results.prefix(recentLimit)).enumerated() {
                if let previous = jobs.first(where: { $0.summary.jobID == summary.jobID }),
                   previous.summary.revision >= summary.revision, previous.controls.isEmpty { continue }
                let result = try await source.actions.job(summary)
                guard !Task.isCancelled, self.source === source else { return }
                history.append((position, result))
            }
        } catch {
            if !Task.isCancelled, self.source === source { errorMessage = error.localizedDescription }
        }
    }

    func submitted(_ job: FolioJobSnapshot) {
        guard merge(job), let source, job.isTracking else { return }
        subscribe(job.summary, on: source)
    }

    @discardableResult
    private func merge(_ job: FolioJobSnapshot, at position: Int = 0) -> Bool {
        guard let instance, instance.utf8.elementsEqual(job.summary.instanceID.utf8) else { return false }
        if let index = jobs.firstIndex(where: { $0.summary.jobID == job.summary.jobID }) {
            let previous = jobs[index].summary
            guard ActionRequestID(previous) == ActionRequestID(job.summary) else { return false }
            // A paused job can lose its live run across a restart at the same revision.
            if previous == job.summary, job.recoveryPending {
                jobs[index] = job
                return false
            }
            // A retry capability expires when consumed or after a relaunch.
            // This does not change the original terminal history revision.
            if previous == job.summary, !job.isTracking, job.controls.isEmpty {
                jobs[index].controls = []
                return false
            }
            guard previous.revision < job.summary.revision else { return false }
            if job.isTracking {
                jobs[index] = job
                return true
            }
            // A long-running job may finish after many newer ones. Keep the
            // result visible as soon as it leaves the active group.
            jobs.remove(at: index)
        }
        jobs.insert(job, at: min(position, jobs.endIndex))
        if !job.isTracking && jobs.count > recentLimit {
            let cleared = source?.actions.clearedJobIDs ?? []
            var finished = 0
            jobs.removeAll { job in
                if job.isActive { return false }
                if cleared.contains(job.summary.jobID) { return true }
                finished += 1
                return finished > recentLimit
            }
        }
        return true
    }

    private func subscribe(_ summary: FolioJobSummary, on localFiles: LocalDirectorySource) {
        let id = summary.jobID
        guard subscriptions[id] == nil else { return }
        subscriptions[id] = Task { [weak self] in
            do {
                try await localFiles.actions.watch(summary) { snapshot in
                    guard !Task.isCancelled, let self else { return false }
                    self.merge(snapshot)
                    return true
                }
            } catch {
                if !Task.isCancelled { self?.errorMessage = error.localizedDescription }
            }
            if !Task.isCancelled { self?.subscriptions[id] = nil }
        }
    }

    func canControl(_ command: FolioJobControl, in job: FolioJobSnapshot) -> Bool {
        source != nil && job.controls.contains(command) && !resolving.contains(job.summary.jobID)
    }

    func control(_ command: FolioJobControl, in job: FolioJobSnapshot) async {
        let id = job.summary.jobID
        guard let source, let current = jobs.first(where: { $0.summary.jobID == id }),
              canControl(command, in: current), ActionRequestID(current.summary) == ActionRequestID(job.summary),
              canControl(command, in: job) else { return }
        resolving.insert(id)
        defer { if self.source === source { resolving.remove(id) } }
        do {
            let result = try await source.actions.control(command, in: job)
            guard self.source === source else { return }
            submitted(result)
            if command == .retryFailed, let index = jobs.firstIndex(where: { $0.summary.jobID == id }) {
                jobs[index].controls = []
            }
        } catch {
            guard self.source === source else { return }
            await refresh()
            if self.source === source { errorMessage = error.localizedDescription }
        }
    }

    func decideRecovery(_ decision: FolioRecoveryDecision, in job: FolioJobSnapshot,
                        generation: Int) async throws -> FolioJobSnapshot {
        let id = job.summary.jobID
        guard generation == subscriptionGeneration, let source, job.recoveryPending,
              jobs.contains(where: { $0.summary == job.summary && $0.recoveryPending }),
              resolving.insert(id).inserted else {
            throw ActionFailure.rejected("任务或所在窗口已变化，请重新核对。")
        }
        defer { if generation == subscriptionGeneration { resolving.remove(id) } }
        let result = try await source.actions.decideRecovery(decision, in: job.summary)
        guard generation == subscriptionGeneration else { throw ActionFailure.rejected("所在窗口已变化，请重新核对。") }
        submitted(result)
        return result
    }

    func canResolve(_ job: FolioJobSnapshot) -> Bool {
        source != nil && !job.recoveryPending && job.summary.state == .waiting && !resolving.contains(job.summary.jobID)
    }

    func decide(_ decision: FolioConflictDecision, in job: FolioJobSnapshot) async throws -> FolioJobSnapshot {
        let id = job.summary.jobID
        guard let source, canResolve(job),
              let current = jobs.first(where: { $0.summary.jobID == id }),
              current.summary == job.summary,
              current.conflicts.contains(where: { $0.conflict.conflictID == decision.query.conflictID })
        else { throw ActionFailure.rejected("冲突状态已变化，请刷新后重新确认。") }
        resolving.insert(id)
        defer { if self.source === source { resolving.remove(id) } }
        let result = try await source.actions.decide(decision, in: current.summary)
        guard self.source === source else { throw ActionFailure.rejected("所在窗口已变化，请刷新任务。") }
        submitted(result)
        return result
    }

    func resolve(_ conflict: FolioJobConflict, in job: FolioJobSnapshot,
                 decision: ConflictResolution) async {
        let id = job.summary.jobID
        guard let source, canResolve(job),
              let current = jobs.first(where: { $0.summary.jobID == id }),
              current.summary == job.summary, current.conflicts.contains(where: { $0.conflict == conflict })
        else { return }
        resolving.insert(id)
        defer { if self.source === source { resolving.remove(id) } }
        do {
            let result = try await source.actions.resolve(conflict, in: current.summary, decision: decision)
            if self.source === source { submitted(result) }
        } catch {
            if self.source === source { errorMessage = error.localizedDescription }
        }
    }
}
