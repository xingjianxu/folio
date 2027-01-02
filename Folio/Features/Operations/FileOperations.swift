import Foundation
import Observation
import os

extension Notification.Name {
    static let folioEditSaved = Notification.Name("cn.bixlab.Folio.editSaved")
    static let folioJobSubmitted = Notification.Name("cn.bixlab.Folio.jobSubmitted")
}

@MainActor
final class PendingPermanentDelete {
    let items: [BrowserItem]
    fileprivate var review: DeleteReview?

    fileprivate init(items: [BrowserItem], review: DeleteReview) {
        self.items = items
        self.review = review
    }

    func cancel() { review = nil }
}

/// A single scheduler is shared by all panes and the menu. The browser's
/// selection never crosses a suspension point without a final check.
@MainActor @Observable
final class FileOperations {
    private(set) var clearedJobIDs: Set<String>?
    private unowned let context: FolioContext
    private let scheduler: Task<FileScheduler, Error>
    private let active = OSAllocatedUnfairLock(initialState: false)
    private let archives: LocalArchives
    private var ready: FileScheduler { get async throws { try await scheduler.value } }
    var hasActiveJobs: Bool { active.withLock { $0 } }

    init(context: FolioContext) {
        self.context = context
        let data = context.dataDirectory
        let source = context.source
        let archives = LocalArchives(source: source)
        self.archives = archives
        let active = self.active
        let information = context.information
        scheduler = Task.detached {
            try FileScheduler(source: source, directory: data, archives: archives,
                              information: information, active: active)
        }
    }

    func uses(_ volume: VolumeReceipt) async -> Bool {
        guard hasActiveJobs else { return false }
        return (try? await ready.uses(volume)) ?? true
    }

    func prepareToQuit() async throws {
        // A scheduler that failed to initialize never accepted any work.
        // A running scheduler must finish saving its progress before exit.
        if case .success(let running) = await scheduler.result { try await running.stop() }
    }

    private func announce(_ job: FolioJobSnapshot) -> FolioJobSnapshot {
        NotificationCenter.default.post(name: .folioJobSubmitted, object: job)
        return job
    }

    func submit(_ action: FileAction, timing: TransferTiming = .deferred,
                beforeCommit: () throws -> Void = {}) async throws -> FolioJobSnapshot {
        var intent = try action.request(in: context.instanceID)
        let queue = try await ready
        if intent.hasResultSelection {
            intent.sources = try await context.resolve(intent.resultSelection)
            intent.clearResultSelection()
        }
        try Task.checkCancellation()
        try beforeCommit()
        return announce(try await queue.enqueue(intent, timing: timing))
    }

    func submitEdit(_ header: FolioEditHeader, content: Data) async throws -> FolioJobSnapshot {
        guard header.source.address.local.kind == .file, header.source.id.source == context.source,
              header.sizeBytes == content.count, content.count <= 64 << 20 else { throw ActionFailure.invalidResponse }
        var intent = FileActionPlan()
        intent.requestID = header.requestID
        intent.instanceID = context.instanceID
        intent.kind = .saveEdit
        intent.sources = [header.source]
        return announce(try await ready.enqueue(intent, edit: (header.expectedVersion, content)))
    }

    func inspectArchive(_ source: FolioResource, preview: Bool = false,
                        password: String = "", openAs encoding: ArchiveEncoding? = nil) async throws -> FolioArchiveInspection {
        guard password.utf8.count <= 4096, !password.utf8.contains(0) else { throw ArchiveReader.invalid }
        return try await archives.inspect(source, preview: preview, password: password, openAs: encoding)
    }

    func archivePage(_ request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
        try await archives.page(request)
    }

    func archive(_ request: FileActionPlan, password: String) async throws -> FolioJobSnapshot {
        try request.validateIntent()
        guard password.utf8.count <= 4096, !password.utf8.contains(0) else {
            throw ActionFailure.rejected("压缩包密码无效。")
        }
        var archiveFile: URL?
        if [.addToArchive, .removeFromArchive, .renameArchiveMember].contains(request.kind),
           let first = request.sources.first {
            archiveFile = try await archives.editingTarget(first)
        }
        return announce(try await ready.enqueue(request, password: password, archiveFile: archiveFile))
    }

    func preparePermanentDelete(_ items: [BrowserItem], emptyTrash: Bool = false) async throws -> PendingPermanentDelete {
        let sources = try items.map { try $0.actionSource() }
        guard !items.isEmpty, items.allSatisfy({ $0.resource?.capabilities.delete == true }),
              sources.allSatisfy({ $0.id.source == context.source }) else {
            throw ActionFailure.rejected("无法永久删除所选项目。")
        }
        return PendingPermanentDelete(items: items, review: try await ready.capture(sources, emptyTrash: emptyTrash))
    }

    func confirmPermanentDelete(_ pending: PendingPermanentDelete, selection: [BrowserItem],
                                beforeCommit: () throws -> Void = {}) async throws -> FolioJobSnapshot {
        let review = pending.review
        pending.cancel()
        guard let review, review.sources == (try selection.map { try $0.actionSource() }),
              selection.allSatisfy({ $0.resource?.capabilities.delete == true }) else {
            throw ActionFailure.rejected("删除确认已失效或选区已更改，请重新确认。")
        }
        let queue = try await ready
        var action = FileActionPlan()
        action.instanceID = context.instanceID
        action.requestID = UUID().uuidString
        action.kind = .permanentDelete
        action.sources = review.sources
        try Task.checkCancellation()
        try beforeCommit()
        return announce(try await queue.enqueue(action, review: review))
    }

    func history(latestOnly: Bool = false) async throws -> [FolioHistoryRecord] {
        try await ready.history(latestOnly: latestOnly)
    }

    func historyChecks(_ record: FolioHistoryRecord) async throws -> [FolioUndoAvailability] {
        try await ready.historyChecks(record.job.summary)
    }

    func reverse(_ summary: FolioJobSummary, index: UInt64, inverse: FolioActionKind) async throws -> FolioJobSnapshot {
        announce(try await ready.reverse(summary, index: index, inverse: inverse))
    }

    func historyPolicy(_ directory: FolioLocation, days: UInt32? = nil) async throws -> FolioDirectoryHistory {
        try await ready.policy(directory, days: days)
    }

    func checkSafety(_ summary: FolioJobSummary, index: UInt64) async throws -> FolioSafetyRestore {
        try await ready.safety(summary, index: index, restore: false)
    }

    func restoreSafety(_ summary: FolioJobSummary, index: UInt64) async throws {
        _ = try await ready.safety(summary, index: index, restore: true)
    }

    func recover(_ key: ActionRequestID) async throws -> FolioJobSnapshot {
        announce(try await ready.lookup(key))
    }

    func job(_ summary: FolioJobSummary) async throws -> FolioJobSnapshot {
        try await ready.current(summary)
    }

    func queue(_ change: FolioQueueChange? = nil) async throws -> FolioQueueSnapshot {
        try await ready.queue(change)
    }

    func listJobs(activeOnly: Bool = true) async throws -> [FolioJobSummary] {
        let queue = try await ready
        if clearedJobIDs == nil {
            let saved = await queue.clearedJobIDs
            if clearedJobIDs == nil { clearedJobIDs = saved }
        }
        return await queue.list(activeOnly: activeOnly)
    }

    func clearJobHistory() async throws {
        updateClearedHistory(try await ready.clearJobHistory())
    }

    func removeJobHistory(_ summary: FolioJobSummary) async throws {
        updateClearedHistory(try await ready.removeJobHistory(summary))
    }

    private func updateClearedHistory(_ cleared: Set<String>) {
        // Concurrent windows can resume out of order. The cleared set only grows.
        if cleared.count >= (clearedJobIDs?.count ?? 0) { clearedJobIDs = cleared }
    }

    @discardableResult
    func watch(_ summary: FolioJobSummary,
               receive: (FolioJobSnapshot) async throws -> Bool = { _ in true }) async throws -> FolioJobSnapshot {
        let stream = try await ready.updates(summary)
        for await snapshot in stream {
            try Task.checkCancellation()
            if try await !receive(snapshot) || !snapshot.isTracking { return snapshot }
        }
        throw CancellationError()
    }

    func control(_ command: FolioJobControl, in job: FolioJobSnapshot) async throws -> FolioJobSnapshot {
        let result = try await ready.control(command, job: job)
        return command == .retryFailed ? announce(result) : result
    }

    func recovery(_ summary: FolioJobSummary) async throws -> FolioRecoveryReview {
        try await ready.recovery(summary)
    }

    func decideRecovery(_ decision: FolioRecoveryDecision, in summary: FolioJobSummary) async throws -> FolioJobSnapshot {
        try await ready.decideRecovery(decision, summary: summary)
    }

    func review(_ query: FolioConflictQuery) async throws -> FolioConflictReview {
        try await ready.review(query)
    }

    func decide(_ decision: FolioConflictDecision, in summary: FolioJobSummary) async throws -> FolioJobSnapshot {
        guard decision.query.instanceID == summary.instanceID, decision.query.jobID == summary.jobID,
              decision.query.revision == summary.revision else { throw ActionFailure.invalidResponse }
        return try await ready.decide(decision)
    }

    func resolve(_ conflict: FolioJobConflict, in summary: FolioJobSummary,
                 decision: ConflictResolution) async throws -> FolioJobSnapshot {
        var choice = FolioConflictDecision()
        choice.query = summary.conflictQuery(conflict)
        switch decision {
        case .skip: choice.choice = .skip
        case .keepBoth: choice.choice = .keepBoth
        }
        return try await decide(choice, in: summary)
    }

    func listMessages(_ query: MessageQuery) async throws -> FolioMessagePage {
        try await ready.messages(query)
    }

    func updateMessages(_ change: MessageEdit) async throws {
        try await ready.update(change)
    }

    func trash() async throws -> TrashListing { try await ready.trash() }
}
