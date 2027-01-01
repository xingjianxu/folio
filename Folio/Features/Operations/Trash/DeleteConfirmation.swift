import Foundation
import Observation

@Observable
final class DeleteConfirmation: Identifiable {
    private let location: BrowserLocation
    private let batch: FileOperationBatch
    let trash: [BrowserItem]
    let permanent: [BrowserItem]
    let permanently: Bool
    var includePermanent = false

    enum Phase { case preparing, ready, submitting, failed }
    private(set) var phase = Phase.preparing
    private(set) var message: String?
    private(set) var pendingRequest: ActionRequestID?
    private var pending: PendingPermanentDelete?
    private var completedTrash = false

    static func isAvailable(in browser: BrowserState, items: [BrowserItem]? = nil) -> Bool {
        guard browser.isLive, browser.selectionIsCurrent, browser.collectionID == nil, browser.nameEdit == nil, browser.deletion == nil,
              browser.currentLocation?.fileLocation != nil else { return false }
        let selection = items ?? browser.selectedItems
        guard !selection.isEmpty, items != nil || selection.count == browser.selectedIDs.count else { return false }
        return FileOperationBatch(selection, in: browser).roots.allSatisfy { $0.resource?.capabilities.delete == true }
    }

    static func begin(in browser: BrowserState, permanently: Bool = false) {
        guard isAvailable(in: browser), let location = browser.currentLocation else { return }
        browser.deletion = DeleteConfirmation(location: location,
                                              batch: FileOperationBatch(browser.selectedItems, in: browser),
                                              permanently: permanently)
    }

    private init(location: BrowserLocation, batch: FileOperationBatch, permanently: Bool) {
        self.location = location
        self.batch = batch
        self.permanently = permanently
        trash = permanently ? [] : batch.roots.filter(\.canMoveToTrash)
        permanent = permanently ? batch.roots : batch.roots.filter { !$0.canMoveToTrash }
    }

    private var willDeletePermanently: Bool { permanently || includePermanent }

    var canConfirm: Bool {
        phase == .ready && (!trash.isEmpty || willDeletePermanently && pending != nil)
    }

    var confirmTitle: String {
        var actions: [String] = []
        if !trash.isEmpty { actions.append("移入废纸篓 \(trash.count) 项") }
        if trash.isEmpty || willDeletePermanently { actions.append("永久删除 \(permanent.count) 项") }
        return actions.joined(separator: "，")
    }

    // A directory event may have removed some of the first group's rows
    // before its receipt arrives. Every other identity and capability must match.
    func matches(in browser: BrowserState) -> Bool {
        guard browser.currentLocation == location, browser.selectionIsCurrent else {
            return false
        }
        if !completedTrash { return batch.matches(browser) }
        // Removed folders can take their selected descendants with them.
        // Every surviving row must belong to the original selection, and
        // only rows covered by the completed trash group can be absent.
        let current = browser.selectedItems
        let original = Dictionary(uniqueKeysWithValues: batch.selected.map { ($0.id, $0) })
        let removed = Set(trash.map(\.id))
        let folders = Set(trash.compactMap { item -> Data? in
            guard let resource = item.resource, resource.address.local.kind == .directory else { return nil }
            return resource.address.local.path
        })
        return current.count == browser.selectedIDs.count &&
            current.allSatisfy { original[$0.id]?.resource == $0.resource } &&
            batch.selected.allSatisfy { item in
                if browser.selectedIDs.contains(item.id) || removed.contains(item.id) { return true }
                guard let path = item.resource?.address.local.path else { return false }
                return FileOperationBatch.hasAncestor(of: path, in: folders)
            }
    }

    @MainActor
    func prepare(in browser: BrowserState, using actions: FileOperations?) async {
        guard browser.deletion === self, phase == .preparing else { return }
        do {
            guard let actions else { throw ActionFailure.rejected("文件操作暂不可用。") }
            if !permanent.isEmpty {
                let token = try await actions.preparePermanentDelete(permanent)
                guard !Task.isCancelled, browser.deletion === self, phase == .preparing else {
                    token.cancel()
                    return
                }
                pending = token
            }
            guard matches(in: browser) else { return invalidate() }
            phase = .ready
        } catch {
            fail(error)
        }
    }

    @MainActor
    func cancel(in browser: BrowserState) {
        guard phase != .submitting else { return }
        pending?.cancel()
        pending = nil
        if browser.deletion === self { browser.deletion = nil }
    }

    @MainActor
    func invalidate() {
        guard phase == .ready || phase == .preparing else { return }
        fail(ActionFailure.rejected(FileOperationBatch.stale))
    }

    @MainActor
    func confirm(in browser: BrowserState, using actions: FileOperations?) async {
        guard browser.deletion === self, canConfirm else { return }
        guard matches(in: browser) else { return invalidate() }
        let deletePermanently = willDeletePermanently
        phase = .submitting
        defer {
            pending?.cancel()
            pending = nil
        }
        do {
            guard let actions else { throw ActionFailure.rejected("文件操作暂不可用。") }
            try await batch.validate(in: browser)
            func checkSelection() throws {
                guard browser.deletion === self, matches(in: browser) else {
                    throw ActionFailure.rejected(FileOperationBatch.stale)
                }
            }
            if !trash.isEmpty {
                try await finish(actions.submit(.trash(trash), beforeCommit: checkSelection), using: actions)
                completedTrash = true
            }
            if deletePermanently {
                guard browser.deletion === self, matches(in: browser), let pending else {
                    throw ActionFailure.rejected("选区或确认已失效，未执行永久删除。")
                }
                try await finish(actions.confirmPermanentDelete(pending, selection: permanent,
                                                               beforeCommit: checkSelection), using: actions)
            }
            if browser.outlineActive { browser.refreshExpandedDirectories() }
            if browser.deletion === self { browser.deletion = nil }
        } catch {
            fail(error)
        }
    }

    // Reopen an accepted task without replaying either deletion group.
    @MainActor
    func recover(in browser: BrowserState, using actions: FileOperations?) async {
        guard browser.deletion === self, phase == .failed, let pendingRequest, let actions else { return }
        phase = .submitting
        do {
            try await finish(actions.recover(pendingRequest), using: actions)
            if pendingRequest.kind == .trash && includePermanent {
                completedTrash = true
                fail(ActionFailure.rejected("未执行永久删除。请重新选择并确认。"))
            } else if browser.deletion === self {
                browser.deletion = nil
            }
        } catch {
            fail(error)
        }
    }

    @MainActor
    private func finish(_ accepted: FolioJobSnapshot,
                        using actions: FileOperations) async throws {
        pendingRequest = ActionRequestID(accepted.summary)
        let result = accepted.isTracking ? try await actions.watch(accepted.summary) : accepted
        pendingRequest = nil
        guard result.summary.state == .succeeded else {
            let reason = result.itemFailures.first?.failure ?? "请查看任务详情。"
            throw ActionFailure.rejected("操作未全部完成。\(reason)")
        }
    }

    @MainActor
    private func fail(_ error: Error) {
        pending?.cancel()
        pending = nil
        message = (completedTrash ? "已移入废纸篓 \(trash.count) 项。" : "") + error.localizedDescription
        phase = .failed
    }
}
