import Foundation
import Observation

/// Only identifiers travel through Notification Center. No file names or error details.
struct MessageLink: Codable, Hashable {
    let id: Int64
    let job: SavedJob

    init(_ message: FolioJobMessage) {
        id = message.id
        job = SavedJob(message.job)
    }
}

extension FolioJobMessage {
    var important: Bool {
        switch category {
        case .exception, .conflict, .recovery: true
        case .completion: hasElapsedMs && elapsedMs >= 60_000
        default: false
        }
    }
}

/// One reader per application, independent of the selected window or filter.
@MainActor @Observable
final class JobInbox {
    typealias Category = FolioMessageCategory
    typealias Operation = MessageEdit.Operation
    let source: LocalDirectorySource
    private(set) var page = FolioMessagePage()
    private(set) var category: Category = .all
    private(set) var unreadOnly = false
    private(set) var cursors: [Int64] = []
    private(set) var isReady = false
    private(set) var writing = false
    private(set) var error: String?
    var editError: String?
    var selection: MessageLink?
    @ObservationIgnored private var instance: String?
    @ObservationIgnored private var latest: Int64?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let badge: (UInt64) -> Void
    @ObservationIgnored private let notify: ([FolioJobMessage]) -> Void

    init(source: LocalDirectorySource, badge: @escaping (UInt64) -> Void,
         notify: @escaping ([FolioJobMessage]) -> Void) {
        self.source = source
        self.badge = badge
        self.notify = notify
    }

    func filter(_ category: Category, unreadOnly: Bool) async {
        self.category = category
        self.unreadOnly = unreadOnly
        cursors = []
        await changePage()
    }

    func navigate(older: Bool) async {
        if older, page.hasMore, let last = page.messages.last {
            cursors.append(last.id)
        } else if !older, !cursors.isEmpty {
            cursors.removeLast()
        } else { return }
        await changePage()
    }

    private func changePage() async {
        page.messages = []
        page.hasMore = false
        await refresh()
    }

    private func list(_ id: String, category: Category = .all, unread: Bool = false,
                      before: Int64? = nil) async throws -> FolioMessagePage {
        var request = MessageQuery()
        request.instanceID = id
        request.category = category
        request.unreadOnly = unread
        if let before { request.beforeID = before }
        let result = try await source.actions.listMessages(request)
        var cursor = before
        for message in result.messages {
            try message.job.validate()
            guard message.job.instanceID.utf8.elementsEqual(id.utf8), message.id > 0,
                  cursor.map({ message.id < $0 }) ?? true,
                  category == .all || message.category == category, !unread || !message.isRead
            else { throw ActionFailure.invalidResponse }
            cursor = message.id
        }
        return result
    }

    /// Re-resolve the exact event in the same database. The visible
    /// inbox may be on another page or have a category filter applied.
    func openMessage(instance: String, id: Int64, job: String) async {
        guard id > 0, !job.isEmpty, !instance.isEmpty else { return }
        do {
            let before = id == Int64.max ? nil : id + 1
            let message = try await list(instance, before: before).messages.first
            guard let message, message.id == id, message.job.jobID == job else {
                throw ActionFailure.invalidResponse
            }
            if selection == nil { selection = MessageLink(message) }
        } catch {
            editError = "消息已清除或不可用。"
        }
    }

    func refresh() async {
        generation += 1
        let token = generation
        let id = source.context.instanceID
        if instance != id {
            instance = id
            latest = nil
            page = FolioMessagePage()
            cursors = []
            badge(0)
        }
        do {
            let head = try await list(id)
            // Seed from durable history without replaying old alerts on launch.
            // Catch up across page boundaries when refreshing, even with a filter open.
            var arrivals = [FolioJobMessage]()
            if let latest {
                var batch = head
                while generation == token {
                    arrivals += batch.messages.prefix { $0.id > latest }
                    guard batch.hasMore, let last = batch.messages.last, last.id > latest else { break }
                    batch = try await list(id, before: last.id)
                }
            }
            guard generation == token else { return }
            let visible = category == .all && !unreadOnly && cursors.isEmpty
                ? head : try await list(id, category: category, unread: unreadOnly, before: cursors.last)
            guard generation == token, !Task.isCancelled else { return }
            latest = max(latest ?? 0, head.messages.first?.id ?? 0)
            isReady = true
            error = nil
            if page != visible { page = visible }
            badge(visible.unreadCount)
            var seen = Set<String>()
            let alerts = arrivals.filter { seen.insert($0.job.jobID).inserted && !$0.isRead && $0.important }
            if !alerts.isEmpty { notify(alerts) }
        } catch {
            guard generation == token else { return }
            isReady = false
            self.error = "无法读取消息，请检查本地数据目录。"
        }
    }

    /// Freeze both the scope and the instance before opening a confirmation dialog.
    func request(_ action: Operation, for message: FolioJobMessage? = nil) -> MessageEdit? {
        guard let first = message ?? page.messages.first else { return nil }
        var update = MessageEdit()
        update.instanceID = first.job.instanceID
        update.operation = action
        if message != nil {
            update.messageID = first.id
        } else {
            guard cursors.isEmpty, !unreadOnly else { return nil }
            update.throughID = first.id
            update.category = category
        }
        return update
    }

    func markOpened(_ link: MessageLink) async {
        var update = MessageEdit()
        update.instanceID = link.job.instanceID
        update.operation = .markRead
        update.messageID = link.id
        await apply(update)
    }

    func apply(_ update: MessageEdit) async {
        await apply(update) { editError = $0 }
    }

    func apply(_ update: MessageEdit, onFailure: (String) -> Void) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        do {
            try await source.actions.updateMessages(update)
        } catch {
            onFailure("未能确认消息更改，请刷新后重试。")
        }
        await refresh()
    }
}
