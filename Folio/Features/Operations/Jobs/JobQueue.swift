import Foundation
import Observation

/// One schedule observer per window. Job history stays in JobMonitor.
@MainActor @Observable
final class JobQueue {
    private(set) var snapshot: FolioQueueSnapshot?
    private(set) var editing = false
    private(set) var rates: [String: JobRates] = [:]
    private(set) var readError: String?
    var editError: String?
    @ObservationIgnored private var operations: FileOperations?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var generation = 0

    func bind(_ operations: FileOperations?) {
        generation += 1
        self.operations = operations
        snapshot = nil
        rates.removeAll()
        reading = false
        editing = false
        editError = nil
        readError = nil
    }

    func refresh() async {
        guard let operations, !editing, !reading else { return }
        reading = true
        let token = generation
        defer { if token == generation { reading = false } }
        do {
            let result = try await operations.queue()
            guard token == generation, !Task.isCancelled else { return }
            readError = nil
            snapshot = result
            var samples: [String: JobRates] = [:]
            samples.reserveCapacity(result.entries.count)
            for row in result.entries {
                var rate = rates[row.jobID] ?? JobRates()
                rate.sample(row)
                samples[row.jobID] = rate
            }
            rates = samples
        } catch {
            if token == generation, !Task.isCancelled { readError = error.localizedDescription }
        }
    }

    func change(_ edit: FolioQueueChange.Edit, jobID: String = "") async {
        guard let operations, let original = snapshot, !editing else { return }
        var command = FolioQueueChange()
        command.instanceID = original.instanceID
        command.version = original.version
        command.jobID = jobID
        command.edit = edit
        // Invalidate any in-flight read. Neither it nor a previous subscription
        // can replace the saved queue snapshot or undo a newer optimistic change.
        generation += 1
        let token = generation
        reading = false
        editing = true
        editError = nil
        snapshot = original.preview(edit, for: jobID)
        do {
            let updated = try await operations.queue(command)
            guard generation == token else { return }
            snapshot = updated
            editing = false
            readError = nil
        } catch {
            guard generation == token else { return }
            snapshot = original
            editing = false
            editError = "未能确认调度更改。\(error.localizedDescription)"
            // Refresh to show the current schedule after a concurrent change.
            await refresh()
        }
    }

    struct Row: Identifiable {
        let job: FolioJobSnapshot
        let entry: FolioQueueEntry?
        var id: String { job.summary.jobID }
    }

    /// Join the two snapshots once. Keep unranked jobs in monitor order,
    /// with active jobs ahead of history even during a queue refresh.
    func ordered(_ jobs: [FolioJobSnapshot]) -> [Row] {
        var remaining = Dictionary(uniqueKeysWithValues: jobs.lazy.map { ($0.summary.jobID, $0) })
        var live: [Row] = []
        var finished: [Row] = []
        func append(_ job: FolioJobSnapshot, _ entry: FolioQueueEntry?) {
            let row = Row(job: job, entry: entry)
            if job.isTracking { live.append(row) } else { finished.append(row) }
        }
        for entry in snapshot?.entries ?? [] {
            if let job = remaining.removeValue(forKey: entry.jobID) { append(job, entry) }
        }
        for job in jobs where remaining[job.summary.jobID] != nil { append(job, nil) }
        return live + finished
    }
}

extension FolioQueueSnapshot {
    func preview(_ edit: FolioQueueChange.Edit, for id: String) -> Self {
        var result = self
        let index = entries.firstIndex { $0.jobID == id }
        switch edit {
        case .parallelism(let n): result.parallelism = n
        case .manual(let on): result.manual = on
        case .globalLimit(let n): result.globalLimit = n
        case .priority(let level):
            if let index { result.entries[index].priority = level }
        case .jobLimit(let n):
            if let index { result.entries[index].jobLimit = n }
        case .swap(let other):
            if let index, let next = entries.firstIndex(where: { $0.jobID == other }) {
                result.entries.swapAt(index, next)
            }
        }
        return result
    }
}
