#if os(macOS)
import Foundation
import Observation

struct MenuBarSnapshot {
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
        default: "执行中"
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

@MainActor @Observable
final class MenuBarFeed {
    private(set) var snapshot: MenuBarSnapshot?
    private(set) var readFailed = false

    func run(badge: (UInt64) -> Void) async {
        let context = FolioContext.shared
        let operations = context.operations
        while !Task.isCancelled {
            do {
                let page = try await operations.listMessages(.with { $0.instanceID = context.instanceID })
                let jobs = try await operations.listJobs(activeOnly: true)
                let queue = try await operations.queue()
                snapshot = try MenuBarSnapshot(instance: context.instanceID, jobs: jobs, queue: queue,
                                               page: page, previous: snapshot)
                readFailed = false
                badge(page.unreadCount)
            } catch {
                readFailed = true
            }
            try? await Task.sleep(for: snapshot?.jobs.isEmpty == false ? .seconds(1) : .seconds(2))
        }
    }
}
#endif
