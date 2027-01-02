import Foundation

/// Thin message-center store backed by direct parameterized SQL on `OperationJournal`.
struct MessageStore {
    let journal: OperationJournal
    let source: FolioSourceKey

    static func makeMessage(_ job: ScheduledFileJob, category: FolioMessageCategory) -> FolioJobMessage {
        .with {
            $0.job = job.record.job.summary
            $0.category = category
            $0.createdMs = ScheduledFileJob.now
            $0.elapsedMs = UInt64(max(0, $0.createdMs - job.accepted))
            if job.record.job.hasFailure { $0.reason = job.record.job.failure }
            else if let first = job.record.job.itemFailures.first { $0.reason = first.failure }
        }
    }

    func list(_ query: MessageQuery) throws -> FolioMessagePage {
        guard query.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
        return try journal.messages(query)
    }

    func update(_ change: MessageEdit) throws {
        guard change.instanceID == source.instanceID else { throw ActionFailure.invalidResponse }
        try journal.updateMessages(change)
    }
}
