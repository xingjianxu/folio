import Foundation
import Observation

extension FolioTrashEntry {
    @MainActor var browserItem: BrowserItem {
        var entry = FolioDirectoryEntry()
        entry.resource = resource
        return LocalDirectorySource.item(entry)
    }
}

@MainActor
@Observable
final class TrashActions {
    var selection: Set<FolioResourceID> = []
    private(set) var busy = false
    private(set) var pending: PendingPermanentDelete?
    private(set) var waiting: FolioJobSnapshot?
    private(set) var failure: String?
    private(set) var unresolved: ActionRequestID?

    func selected(in entries: [FolioTrashEntry]) -> [FolioTrashEntry] {
        let matches = entries.filter { selection.contains($0.resource.id) }
        return matches.count == selection.count ? matches : []
    }

    func prepareEmpty(_ entries: [FolioTrashEntry], using operations: FileOperations) async {
        guard !busy, pending == nil, !entries.isEmpty else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            pending = try await operations.preparePermanentDelete(entries.map(\.browserItem), emptyTrash: true)
        } catch {
            failure = error.localizedDescription
        }
    }

    func cancelEmpty() {
        pending?.cancel()
        pending = nil
    }

    enum Operation {
        case restore([FolioTrashEntry], FolioResource?)
        case empty
        case resolve(ConflictResolution)
        case recover
    }

    func run(_ operation: Operation, localFiles: LocalDirectorySource, refresh: () -> Void) async {
        guard !busy else { return }
        busy = true
        failure = nil
        defer { busy = false }
        let operations = localFiles.actions
        do {
            let accepted: FolioJobSnapshot
            switch operation {
            case let .restore(entries, target):
                guard !entries.isEmpty, target != nil || entries.allSatisfy(\.hasOriginal) else {
                    throw ActionFailure.rejected("原路径未知，请指定还原位置。")
                }
                if let target {
                    let query = DirectoryQuery(location: target.transferLocation, ascending: true, text: "", locate: false)
                    guard let location = target.transferLocation.fileLocation else { throw DirectoryFailure(.stale) }
                    let current = try await localFiles.page(for: query.request(at: location, offset: 0, limit: 1)).directory
                    guard current.id == target.id, current.address == target.address, current.capabilities.write else {
                        throw ActionFailure.rejected("目标文件夹已更改或不可写，请重新选择。")
                    }
                }
                accepted = try await operations.submit(.restore(entries.map(\.browserItem), to: target?.transferLocation))
            case .empty:
                guard let pending else { return }
                self.pending = nil
                accepted = try await operations.confirmPermanentDelete(pending, selection: pending.items)
            case let .resolve(decision):
                guard let waiting, let item = waiting.conflicts.first else { return }
                accepted = try await operations.resolve(item.conflict, in: waiting.summary, decision: decision)
            case .recover:
                guard let unresolved else { return }
                accepted = try await operations.recover(unresolved)
            }
            unresolved = ActionRequestID(accepted.summary)
            waiting = nil
            let result = try await operations.watch(accepted.summary) { $0.summary.state != .waiting }
            unresolved = nil
            if result.summary.state == .waiting {
                waiting = result
            } else if result.needsAttention || ![.succeeded, .partial].contains(result.summary.state) {
                failure = "操作未全部完成。请查看后台任务详情。"
            }
            refresh()
        } catch {
            failure = error.localizedDescription
        }
    }
}
