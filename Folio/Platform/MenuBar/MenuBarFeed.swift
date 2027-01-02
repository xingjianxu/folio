#if os(macOS)
import Foundation
import Observation

struct MenuBarSnapshot: Equatable {
    let jobs: [FolioJobSummary]
    let messages: [FolioJobMessage]
    let unread: UInt64
    let rates: [String: JobRates]

    enum Failure: Error { case invalidResponse }

    init(instance: String, jobs: [FolioJobSummary], queue: FolioQueueSnapshot,
         page: FolioMessagePage, previous: Self?) throws {
        guard queue.instanceID == instance,
              Set(jobs.map(\.jobID)).count == jobs.count,
              Set(queue.entries.map(\.jobID)).count == queue.entries.count else { throw Failure.invalidResponse }
        for job in jobs {
            try job.validate()
            guard job.instanceID == instance else { throw Failure.invalidResponse }
        }
        var cursor: Int64?
        for message in page.messages {
            try message.job.validate()
            guard message.job.instanceID == instance, message.id > 0, cursor.map({ message.id < $0 }) ?? true
            else { throw Failure.invalidResponse }
            cursor = message.id
        }
        var rates: [String: JobRates] = [:]
        for row in queue.entries where row.phase == .executing {
            var value = previous?.rates[row.jobID] ?? JobRates()
            value.sample(row)
            rates[row.jobID] = value
        }
        self.jobs = jobs
        self.rates = rates
        self.messages = Array(page.messages.prefix(3))
        self.unread = page.unreadCount
    }

    func detail(_ job: FolioJobSummary) -> String {
        var text = switch job.state {
        case .waiting: "等待决定"
        case .queued: "排队中"
        case .paused: "已暂停"
        default: job.verification != nil ? "校验中" : "执行中"
        }
        if (job.state == .running || job.state == .paused), let verification = job.verification {
            if verification.bytesTotal > 0 {
                text += " · 已校验 \(verification.bytesDone.jobSize) / \(verification.bytesTotal.jobSize)"
            }
            return text
        }
        if job.hasBytesTotal || job.bytesDone > 0 {
            text += " · \(job.bytesDone.jobSize)"
            if job.hasBytesTotal { text += " / \(job.bytesTotal.jobSize)" }
        }
        if job.state == .running, let speed = rates[job.jobID]?.values.last {
            text += " · \(UInt64(min(speed, Double(Int64.max))).jobSize)/s"
        }
        return text
    }
}

// Size each preview once per opening. New arrivals can scroll into view
// without moving commands, and surviving messages retain their button slots.
struct MenuBarPreview: Equatable {
    let jobRows: Int
    let messageRows: Int
    private(set) var slots: [Int64?]

    init(snapshot: MenuBarSnapshot?) {
        jobRows = max(1, min(3, snapshot?.jobs.count ?? 0))
        messageRows = max(1, snapshot?.messages.count ?? 0)
        slots = snapshot?.messages.map(\.id) ?? []
    }

    mutating func update(_ ids: [Int64]) {
        slots = slots.map { id in id.flatMap { ids.contains($0) ? $0 : nil } }
        for id in ids where !slots.contains(id) {
            if let index = slots.firstIndex(of: nil) { slots[index] = id }
            else { slots.append(id) }
        }
    }
}

@MainActor @Observable
final class MenuBarFeed {
    private(set) var preview = MenuBarPreview(snapshot: nil)

    func preparePanel() {
        preview = MenuBarPreview(snapshot: snapshot)
    }

    private(set) var snapshot: MenuBarSnapshot?
    private(set) var readFailed = false
    private(set) var clearError: String?
    private let inbox: JobInbox
    private let badge: (UInt64) -> Void
    private var clearing = false
    private var generation = 0

    init(inbox: JobInbox, badge: @escaping (UInt64) -> Void) {
        self.inbox = inbox
        self.badge = badge
    }

    var canClear: Bool {
        !clearing && !inbox.writing && !readFailed && snapshot?.messages.isEmpty == false
    }

    func clearMessages(through newest: FolioJobMessage) async {
        guard canClear else { return }
        clearing = true
        defer { clearing = false }
        clearError = nil
        let request = MessageEdit(instanceID: newest.job.instanceID, operation: .clear, scope: .throughID(newest.id))
        await inbox.apply(request) { clearError = $0 }
        await refresh()
    }

    func run() async {
        while !Task.isCancelled {
            if !clearing { await refresh() }
            try? await Task.sleep(for: snapshot?.jobs.isEmpty == false ? .seconds(1) : .seconds(2))
        }
    }

    func refresh() async {
        // A poll started before a clear must not restore the previous unread count.
        generation += 1
        let token = generation
        let context = inbox.source.context
        let operations = context.operations
        do {
            let page = try await operations.listMessages(.with { $0.instanceID = context.instanceID })
            let jobs = try await operations.listJobs(activeOnly: true)
            let queue = try await operations.queue()
            guard generation == token else { return }
            let next = try MenuBarSnapshot(instance: context.instanceID, jobs: jobs, queue: queue,
                                            page: page, previous: snapshot)
            if readFailed { readFailed = false }
            if page.messages.isEmpty, clearError != nil { clearError = nil }
            let unreadChanged = snapshot?.unread != next.unread
            if snapshot?.messages.map(\.id) != next.messages.map(\.id) {
                preview.update(next.messages.map(\.id))
            }
            if snapshot != next { snapshot = next }
            if unreadChanged { badge(next.unread) }
        } catch {
            if generation == token, !readFailed { readFailed = true }
        }
    }
}
#endif
