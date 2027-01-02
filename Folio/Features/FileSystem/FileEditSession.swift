#if os(macOS)
import Foundation
import CryptoKit
import Observation

/// Explicit opt-in for built-in editors. Always edit the full original bytes,
/// never a truncated preview, thumbnail or a stale file path.
@MainActor @Observable
final class FileEditSession {
    private nonisolated static let limit = 64 * 1024 * 1024
    private let localFiles: LocalDirectorySource
    private var version: Data
    private var original: Data
    private(set) var item: BrowserItem
    private(set) var isSaving = false
    private(set) var recoveryWarning: String?
    var draft: Data

    var hasChanges: Bool { draft != original }

    private init(localFiles: LocalDirectorySource, item: BrowserItem, bytes: Data, version: Data) {
        self.localFiles = localFiles
        self.item = item
        self.version = version
        original = bytes
        draft = bytes
    }

    static func canEdit(_ item: BrowserItem) -> Bool {
        guard let file = item.resource, file.address.local.kind == .file,
              file.hasSizeBytes, file.sizeBytes <= limit else { return false }
        return file.capabilities.read && file.capabilities.write && file.capabilities.delete
    }

    static func begin(_ item: BrowserItem, using localFiles: LocalDirectorySource) async throws -> FileEditSession {
        guard canEdit(item), let resource = item.resource else {
            throw ActionFailure.rejected("只可编辑可写且不超过 64 MiB 的本机文件。")
        }
        let current = try await SavedResource(resource).previewItem(using: localFiles)
        guard canEdit(current), let file = current.resource else {
            throw ActionFailure.rejected("文件无法写入。")
        }
        let (bytes, version) = try await read(file, using: localFiles)
        return FileEditSession(localFiles: localFiles, item: current, bytes: bytes, version: version)
    }

    @concurrent
    private static func read(_ file: FolioResource, using localFiles: LocalDirectorySource) async throws -> (Data, Data) {
        let bytes = try await localFiles.context.withLocalRead(for: file.id) { read in
            guard read.size == file.sizeBytes, read.size <= limit else {
                throw ActionFailure.rejected("无法确认文件版本，请重新打开文件。")
            }
            return try await read.read(offset: 0, count: Int(read.size))
        }
        return (bytes, Data(SHA256.hash(data: bytes)))
    }

    /// Resume observing the same edit after cancellation. Keep the submitted
    /// bytes separate from newer keystrokes while the save is in flight.
    private var pending: (key: ActionRequestID, bytes: Data)?

    @discardableResult
    func save(in browser: BrowserState? = nil) async throws -> BrowserItem {
        guard !isSaving else { throw ActionFailure.rejected("正在保存。") }
        guard pending != nil || hasChanges else { return item }
        isSaving = true
        defer { isSaving = false }
        let selection = browser?.localFiles === localFiles ? browser?.selectionForSaving(item) : nil
        let source = try item.actionSource()
        let bytes = pending?.bytes ?? draft
        guard bytes.count <= Self.limit else { throw ActionFailure.rejected("保存内容超过 64 MiB。") }
        let accepted: FolioJobSnapshot
        if let pending {
            accepted = try await localFiles.actions.recover(pending.key)
        } else {
            var header = FolioEditHeader()
            header.source = source
            header.requestID = UUID().uuidString
            header.expectedVersion = version
            header.sizeBytes = UInt64(bytes.count)
            accepted = try await localFiles.actions.submitEdit(header, content: bytes)
            pending = (ActionRequestID(accepted.summary), bytes)
        }
        let job = try await localFiles.actions.watch(accepted.summary)
        guard job.summary.state == .succeeded else {
            pending = nil
            throw ActionFailure.rejected("保存未完成，请检查文件版本、权限和任务结果。草稿已保留。")
        }
        guard job.items.count == 1, let result = job.items.first, result.state == .completed,
              result.source == source, result.hasOutput, result.output.address == source.address,
              result.output.id.source == source.id.source else { throw ActionFailure.invalidResponse }

        let output = result.output
        let (saved, nextVersion) = try await Self.read(output, using: localFiles)
        guard saved == bytes else {
            throw ActionFailure.rejected("保存后文件已再次更改，草稿已保留。")
        }
        pending = nil
        version = nextVersion
        original = bytes
        var entry = FolioDirectoryEntry()
        entry.resource = output
        item = LocalDirectorySource.item(entry)
        NotificationCenter.default.post(name: .folioEditSaved, object: result)
        if let browser, let selection, browser.localFiles === localFiles {
            await browser.refreshAfterSaving(item, selection: selection)
        }
        do {
            _ = try await localFiles.actions.checkSafety(job.summary, index: 0)
            recoveryWarning = nil
        } catch {
            recoveryWarning = "已保存。无法确认可恢复旧内容。\(error.localizedDescription)"
        }
        return item
    }
}
#endif
