import Foundation

/// Thread-safe bridge between `FileScheduler` and blocking native `copyfile(3)` /
/// verification threads for pause, cancellation, and global/per-job bandwidth throttling.
/// Uses `NSCondition` for immediate wake-ups instead of `Thread.sleep` polling.
final class TransferThrottle: @unchecked Sendable {
    private struct JobState {
        var paused = false
        var cancelled = false
        var limit: UInt64 = 0
        var budget: TimeInterval = 0
    }

    private struct State {
        var stopping = false
        var globalLimit: UInt64 = 0
        var sharedBudget: TimeInterval = 0
        var jobs: [String: JobState] = [:]
        var asyncWaiters: [String: [UUID: CheckedContinuation<Void, Error>]] = [:]
        var cancelledWaiters: Set<UUID> = []
    }

    private let condition = NSCondition()
    private var state = State()

    private func withCondition<T>(_ body: () -> T) -> T {
        condition.lock()
        defer { condition.unlock() }
        return body()
    }

    private func resumeAll(_ continuations: [CheckedContinuation<Void, Error>], error: Error? = nil) {
        for continuation in continuations {
            if let error {
                continuation.resume(throwing: error)
            } else {
                continuation.resume()
            }
        }
    }

    func broadcast() {
        withCondition {
            condition.broadcast()
        }
    }

    func setStopping(_ value: Bool) {
        let toCancel: [CheckedContinuation<Void, Error>] = withCondition {
            state.stopping = value
            condition.broadcast()
            guard value else { return [] }
            let waiters = state.asyncWaiters.values.flatMap(\.values)
            state.asyncWaiters.removeAll()
            return Array(waiters)
        }
        resumeAll(toCancel, error: CancellationError())
    }

    func setGlobalLimit(_ limit: UInt64) {
        withCondition {
            state.globalLimit = limit
            state.sharedBudget = 0
            condition.broadcast()
        }
    }

    func setJobLimit(_ limit: UInt64, for jobID: String) {
        withCondition {
            state.jobs[jobID, default: JobState()].limit = limit
            state.jobs[jobID]?.budget = 0
            condition.broadcast()
        }
    }

    func setPaused(_ paused: Bool, for jobID: String) {
        let toResume: [CheckedContinuation<Void, Error>] = withCondition {
            state.jobs[jobID, default: JobState()].paused = paused
            condition.broadcast()
            guard !paused else { return [] }
            let waiters = state.asyncWaiters.removeValue(forKey: jobID)?.values
            return waiters.map(Array.init) ?? []
        }
        resumeAll(toResume)
    }

    func setCancelled(_ cancelled: Bool, for jobID: String) {
        let toCancel: [CheckedContinuation<Void, Error>] = withCondition {
            state.jobs[jobID, default: JobState()].cancelled = cancelled
            condition.broadcast()
            guard cancelled else { return [] }
            let waiters = state.asyncWaiters.removeValue(forKey: jobID)?.values
            return waiters.map(Array.init) ?? []
        }
        resumeAll(toCancel, error: CancellationError())
    }

    func register(jobID: String, limit: UInt64, paused: Bool) {
        withCondition {
            state.jobs[jobID] = JobState(paused: paused, cancelled: false, limit: limit, budget: 0)
            condition.broadcast()
        }
    }

    func unregister(jobID: String) {
        let toCancel: [CheckedContinuation<Void, Error>] = withCondition {
            _ = state.jobs.removeValue(forKey: jobID)
            condition.broadcast()
            let waiters = state.asyncWaiters.removeValue(forKey: jobID)?.values
            return waiters.map(Array.init) ?? []
        }
        resumeAll(toCancel, error: CancellationError())
    }

    func effectiveLimit(for jobID: String) -> UInt64 {
        withCondition {
            let global = state.globalLimit
            let individual = state.jobs[jobID]?.limit ?? 0
            if global > 0 && individual > 0 { return min(global, individual) }
            return max(global, individual)
        }
    }

    func isActive(jobID: String) -> Bool {
        withCondition {
            guard !state.stopping else { return false }
            return state.jobs[jobID]?.cancelled != true
        }
    }

    /// Blocks the calling transfer thread via `NSCondition` while paused or waiting for rate budget.
    /// Wakes immediately on resume, limit change, cancellation, or shutdown.
    /// Returns `false` if cancelled or stopping.
    func wait(jobID: String, bytes: UInt64, isTaskCancelled: () -> Bool) -> Bool {
        var remainingBytes = bytes
        condition.lock()
        defer { condition.unlock() }
        while true {
            if isTaskCancelled() { return false }
            guard !state.stopping, state.jobs[jobID]?.cancelled != true else {
                return false
            }
            if state.jobs[jobID]?.paused == true {
                condition.wait(until: Date(timeIntervalSinceNow: 0.05))
                continue
            }
            let now = ProcessInfo.processInfo.systemUptime
            let global = state.globalLimit
            let individual = state.jobs[jobID]?.limit ?? 0
            if remainingBytes > 0 {
                if global > 0 {
                    let base = max(now, state.sharedBudget)
                    state.sharedBudget = base + Double(remainingBytes) / Double(global)
                }
                if individual > 0 {
                    var job = state.jobs[jobID, default: JobState()]
                    let base = max(now, job.budget)
                    job.budget = base + Double(remainingBytes) / Double(individual)
                    state.jobs[jobID] = job
                }
                remainingBytes = 0
            }
            let next = max(global > 0 ? state.sharedBudget : 0,
                           individual > 0 ? (state.jobs[jobID]?.budget ?? 0) : 0)
            if next > now {
                condition.wait(until: Date(timeIntervalSinceNow: min(0.05, next - now)))
                continue
            }
            return true
        }
    }

    private enum AsyncStep {
        case proceed
        case cancelled
        case paused
        case sleep(TimeInterval)
    }

    private func nextAsyncStep(jobID: String) -> AsyncStep {
        withCondition {
            guard !state.stopping, state.jobs[jobID]?.cancelled != true else {
                return .cancelled
            }
            if state.jobs[jobID]?.paused == true {
                return .paused
            }
            let now = ProcessInfo.processInfo.systemUptime
            let next = max(state.globalLimit > 0 ? state.sharedBudget : 0,
                           (state.jobs[jobID]?.limit ?? 0) > 0 ? (state.jobs[jobID]?.budget ?? 0) : 0)
            if next > now {
                return .sleep(min(0.05, next - now))
            }
            return .proceed
        }
    }

    private func registerAsyncWaiter(jobID: String, token: UUID, continuation: CheckedContinuation<Void, Error>) {
        enum Action {
            case parked
            case resume
            case cancel
        }
        let action: Action = withCondition {
            if state.cancelledWaiters.remove(token) != nil { return .cancel }
            guard !state.stopping, state.jobs[jobID]?.cancelled != true else { return .cancel }
            guard state.jobs[jobID]?.paused == true else { return .resume }
            state.asyncWaiters[jobID, default: [:]][token] = continuation
            return .parked
        }
        switch action {
        case .parked: break
        case .resume: continuation.resume()
        case .cancel: continuation.resume(throwing: CancellationError())
        }
    }

    private func cancelAsyncWaiter(jobID: String, token: UUID) {
        let removed: CheckedContinuation<Void, Error>? = withCondition {
            if let existing = state.asyncWaiters[jobID]?.removeValue(forKey: token) {
                if state.asyncWaiters[jobID]?.isEmpty == true {
                    state.asyncWaiters.removeValue(forKey: jobID)
                }
                return existing
            }
            state.cancelledWaiters.insert(token)
            return nil
        }
        removed?.resume(throwing: CancellationError())
    }

    private func clearCancelledWaiter(_ token: UUID) {
        withCondition {
            _ = state.cancelledWaiters.remove(token)
        }
    }

    /// Non-polling async gate for scheduler task loops. Suspends via continuation while
    /// paused and wakes immediately on resume, cancel, or shutdown.
    func waitUntilActive(jobID: String) async throws {
        while true {
            try Task.checkCancellation()
            switch nextAsyncStep(jobID: jobID) {
            case .proceed:
                return
            case .cancelled:
                throw CancellationError()
            case .paused:
                let token = UUID()
                defer { clearCancelledWaiter(token) }
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        registerAsyncWaiter(jobID: jobID, token: token, continuation: continuation)
                    }
                } onCancel: {
                    cancelAsyncWaiter(jobID: jobID, token: token)
                }
            case .sleep(let duration):
                try await Task.sleep(for: .seconds(duration))
            }
        }
    }
}
