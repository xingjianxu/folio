import Foundation
import Observation

enum BrowserNameCommand: CaseIterable {
    case newFolder, newFile, newClipboardFile, rename

    var title: String {
        switch self {
        case .newFolder: "新建文件夹"
        case .newFile: "新建文件"
        case .newClipboardFile: "从剪贴板新建文件"
        case .rename: "重命名"
        }
    }

    var symbol: String {
        switch self {
        case .newFolder: "folder.badge.plus"
        case .newFile: "doc.badge.plus"
        case .newClipboardFile: "doc.on.clipboard"
        case .rename: "pencil"
        }
    }

    func isAvailable(in browser: BrowserState, items: [BrowserItem]? = nil) -> Bool {
        guard browser.isLive, browser.nameEdit == nil, browser.deletion == nil, browser.requestID == nil,
              browser.failedLocation == nil else { return false }
        if self != .rename { return browser.directory?.resource?.capabilities.write == true }
        guard browser.selectionIsCurrent, (items?.count ?? browser.selectedIDs.count) == 1,
              let item = (items ?? browser.selectedItems).first else { return false }
        return browser.parentDirectory(of: item)?.capabilities.write == true &&
            item.resource?.capabilities.delete == true
    }

    @MainActor
    func begin(in browser: BrowserState, includeSelection: Bool = true) {
        guard isAvailable(in: browser), let directory = browser.directory else { return }
        let selection = self == .newFolder && includeSelection && browser.selectionIsCurrent && !browser.selectedIDs.isEmpty
            ? directory.resource.map { TransferSelection.capture(in: browser, origin: $0) } : nil
        let single = self == .rename || (includeSelection && self != .newClipboardFile && browser.selectedIDs.count == 1)
        let item = single ? browser.selectedItems.first : nil
        let parent = self == .rename && browser.outlineActive ? item.flatMap { browser.parentDirectory(of: $0) } : nil
        let edit = BrowserNameEdit(command: self, directory: directory, selection: selection,
                                   item: item, parent: parent)
        if self == .newClipboardFile { edit.readClipboard() }
        browser.nameEdit = edit
        if self == .rename { browser.revealID = item?.id }
    }
}

@Observable
final class BrowserNameEdit: Identifiable {
    let command: BrowserNameCommand
    let folder: String
    let selection: TransferSelection?
    private(set) var moveReport: FolioJobSnapshot?
    let location: BrowserLocation
    let templateCandidate: StaticTemplate?
    let item: BrowserItem?
    @ObservationIgnored var renameFieldID: UUID?
    var usesRenameBar = false
    private let parent: FolioResource?
    var draft = CreationDraft() {
        didSet {
            // Restoring text-field focus can write back the same value.
            if oldValue != draft {
                message = nil
                failures = []
            }
        }
    }
    var name: String {
        get { draft.name }
        set { draft.name = newValue }
    }
    private(set) var failures: [String] = []
    private(set) var message: String?
    private(set) var isSubmitting = false
    private(set) var pendingRequest: ActionRequestID?

    init(command: BrowserNameCommand, directory: BrowserDirectory,
         selection: TransferSelection?, item: BrowserItem?, parent: FolioResource?) {
        self.command = command
        self.selection = selection
        self.parent = parent
        folder = parent?.displayName ?? directory.name
        location = directory.location
        self.item = command == .rename ? item : nil
        templateCandidate = command == .rename ? nil : item.flatMap(StaticTemplate.init)
        name = self.item?.fileName ?? ""
    }

    @MainActor
    func readClipboard() {
        do { draft.useClipboard(try CreationPasteboard.read(.general)) }
        catch { message = error.localizedDescription }
    }

    @MainActor
    func cancelRename(in browser: BrowserState) {
        guard command == .rename, browser.nameEdit === self, !isSubmitting else { return }
        browser.nameEdit = nil
        if let owner = browser.archiveOwner, owner.archivePlan?.session?.list === browser,
           case .rename = owner.archivePlan?.operation {
            owner.archivePlan = nil
        }
    }

    @MainActor
    func confirmRename(in browser: BrowserState) async {
        guard browser.nameEdit === self, let item, !isSubmitting else { return }
        if pendingRequest == nil && (name.isEmpty || name == item.fileName) {
            cancelRename(in: browser)
            return
        }
        guard browser.isArchiveListing else {
            await submit(in: browser, opener: .shared)
            return
        }
        guard let owner = browser.archiveOwner, owner.archive?.list === browser,
              let plan = owner.archivePlan, case .rename(let member) = plan.operation,
              member == item.resource, browser.currentLocation == location,
              owner.archive?.entries.contains(member) == true else {
            cancelRename(in: browser)
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let job = try await plan.submit(ArchiveSettings(name: name), destination: nil)
            browser.nameEdit = nil
            owner.trackArchive(plan, job: job, destination: nil)
        } catch { message = error.localizedDescription }
    }

    private func intent(in browser: BrowserState) throws -> FileAction {
        guard browser.currentLocation == location else {
            throw ActionFailure.rejected("当前文件夹已更改，请取消后重新操作。")
        }
        if draft.moveSelection && draft.template == nil {
            guard command == .newFolder, !draft.isBatch, let selection,
                  browser.directory?.resource?.id == selection.origin.id else {
                throw ActionFailure.rejected("当前文件夹已更改，请重新选择。")
            }
            guard selection.isVisible(in: browser) else { throw ActionFailure.rejected(FileOperationBatch.stale) }
            if let problem = selection.problem(.move, destination: nil) {
                throw ActionFailure.rejected(problem)
            }
            return .moveToNewDirectory(selection.items, name: name, in: location)
        }
        switch command {
        case .newFolder, .newFile, .newClipboardFile: return try draft.action(for: command, in: location)
        case .rename:
            guard let item, browser.selectionIsCurrent, browser.selectedIDs == [item.id],
                  parent == nil || browser.parentDirectory(of: item)?.id == parent?.id,
                  browser.selectedItems.first?.resource?.address == item.resource?.address else {
                throw ActionFailure.rejected("所选项目已更改，请重新选择。")
            }
            return .rename(item, to: name)
        }
    }

    @MainActor
    func submit(in browser: BrowserState, opener: BrowserOpen) async {
        guard browser.nameEdit === self, !isSubmitting, moveReport == nil, !name.isEmpty else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        message = nil
        failures = []
        do {
            guard let actions = browser.localFiles?.actions else {
                throw ActionFailure.rejected("当前目录不可用。")
            }
            let accepted: FolioJobSnapshot
            if let pendingRequest {
                accepted = try await actions.recover(pendingRequest)
            } else {
                if draft.moveSelection { try await selection?.batch?.validate(in: browser) }
                guard browser.nameEdit === self else { return }
                let action = try intent(in: browser)
                let moving = draft.moveSelection && draft.template == nil
                accepted = try await actions.submit(action) {
                    if moving || command == .rename {
                        guard browser.nameEdit === self else { throw ActionFailure.rejected(FileOperationBatch.stale) }
                        _ = try intent(in: browser)
                    }
                }
                pendingRequest = ActionRequestID(accepted.summary)
            }

            // A conflict is a durable waiting job. Finish that attempt without
            // replacing anything before letting the user try a different name.
            let done = try await actions.watch(accepted.summary) { snapshot in
                if snapshot.summary.state == .waiting {
                    // Keep move conflicts for the job panel's explicit decision.
                    if snapshot.summary.kind == .moveToNewDirectory { return false }
                    guard let conflict = snapshot.conflicts.first?.conflict else {
                        throw ActionFailure.invalidResponse
                    }
                    _ = try await actions.resolve(conflict, in: snapshot.summary, decision: .skip)
                }
                return true
            }
            pendingRequest = nil
            guard browser.nameEdit === self else { return }
            guard let result = done.items.first else { throw ActionFailure.invalidResponse }
            if done.summary.kind == .moveToNewDirectory && done.summary.state != .succeeded {
                if result.state == .failed && !result.hasOutput {
                    message = (result.hasFailure ? result.failure : "新建文件夹失败。") + "移动未开始。"
                } else {
                    // Once creation succeeded never submit this selection twice.
                    moveReport = done
                }
                return
            }
            if draft.isBatch {
                let errors = try draft.retainFailures(done.items)
                if !errors.isEmpty {
                    failures = errors
                    message = "已创建 \(done.items.count - errors.count) 项，请修正以下 \(errors.count) 项。"
                    return
                }
            }
            if result.state == .skipped {
                message = "此文件夹中已有同名项目，请换一个名称。"
            } else if result.state == .completed, result.hasOutput {
                browser.nameEdit = nil
                guard browser.currentLocation == location else { return }
                if command != .rename, draft.template == nil, draft.openAfterCreation,
                   done.items.count == 1 || draft.moveSelection {
                    await opener.openCreated(result.output, in: browser, root: location)
                } else if command == .rename || draft.lines.first?.contains("/") == false {
                    browser.reveal(result.output, in: parent?.transferLocation ?? location)
                }
            } else {
                message = result.hasFailure ? result.failure : "操作未完成，请检查名称和文件夹权限。"
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

extension DirectoryQuery {
    /// Locate reports the first fuzzy match. For short names the actual output
    /// can be much farther down. Probe from that hint one versioned page at a
    /// time, then request the normal unfiltered window at the verified row.
    @MainActor
    func row(of output: FolioResource, using client: any DirectoryEventClient) async throws -> Int? {
        // Only local directories support the paged locate query. A collection
        // reload resolves the saved output in its full membership snapshot.
        guard let target = location?.fileLocation, target.address.local.kind == .directory else { return nil }
        let hint = DirectoryQuery(location: location, ascending: ascending, text: output.displayName,
                                  locate: true, excludeHidden: excludeHidden, visibility: visibility)
        let first = try await client.page(for: hint.request(at: target, offset: 0, limit: 1))
        guard first.total > DirectoryWindow.size, first.hasLocatedIndex, first.hasVersion else { return nil }
        var offset = first.locatedIndex
        while offset < first.total {
            try Task.checkCancellation()
            var request = hint.request(at: target, offset: offset, limit: Int32(DirectoryWindow.size))
            request.window.expectedVersion = first.version
            let page = try await client.page(for: request)
            guard page.version == first.version, page.offset == offset, !page.entries.isEmpty else {
                throw DirectoryFailure(.staleResult)
            }
            if let index = page.entries.firstIndex(where: {
                $0.resource.id == output.id && $0.resource.address == output.address
            }) {
                return Int(offset) + index
            }
            offset += Int64(page.entries.count)
        }
        return nil
    }
}
