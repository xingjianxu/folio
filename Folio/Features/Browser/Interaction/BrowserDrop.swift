import Foundation

/// A drag can contain files from several folders (e.g. a Finder search).
/// Offer only actions that apply to the entire batch.
@MainActor
struct BrowserDrop: Equatable {
    let source: FolioSourceKey
    let button: DragPolicy.Button
    let modifiers: DragPolicy.Modifiers
    let allowed: [TransferKind]

    func decision(for batch: TransferSources.Resolved, to target: FolioResource) -> DragPolicy.Decision {
        var choices = allowed
        var ask = false
        var preferred = TransferKind.move
        for selection in batch.selections {
            switch DragPolicy.resolve(selection, to: target, in: source.instanceID,
                                      button: button, modifiers: modifiers) {
            case .reject(let reason): return .reject(reason)
            case .ask(let kinds):
                ask = true
                choices.removeAll { !kinds.contains($0) }
            case .perform(let kind):
                if kind == .copy { preferred = .copy }
            }
        }
        guard !choices.isEmpty, !batch.items.isEmpty else { return .reject("来源不允许此操作。") }
        if ask { return .ask(choices) }
        if choices.contains(preferred) { return .perform(preferred) }
        if preferred == .move && !modifiers.contains(.command) && choices.contains(.copy) {
            return .perform(.copy)
        }
        return .reject("来源不允许此操作。")
    }

    func action(_ kind: TransferKind, preview: TransferSources.Resolved, to target: FolioResource,
                page: TransferSources.Page) async throws -> FileAction {
        // Pin even an external URL to the exact object previewed. A replacement
        // or a changed default (e.g. a remount) must not silently alter the drop.
        let files = try TransferSources(sources: preview.items.map {
            guard let resource = $0.resource else { throw DirectoryFailure(.stale) }
            return .reference(try SavedResource(resource))
        }, covered: preview.covered)
        return try await files.action(kind, to: target, in: source, validate: { current, folder in
            switch decision(for: current, to: folder) {
            case .perform(kind): break
            case .ask(let choices) where choices.contains(kind): break
            case .reject(let reason): throw ActionFailure.rejected(reason)
            default: throw ActionFailure.rejected("拖放操作已更改，请重新拖入。")
            }
        }, page: page)
    }

    static func summary(_ items: [BrowserItem]) -> String {
        let sizes = items.compactMap(\.byteCount)
        let count = "\(items.count) 项"
        guard !sizes.isEmpty else { return count + " · 大小未知" }
        var total: Int64 = 0
        for size in sizes {
            let (sum, overflow) = total.addingReportingOverflow(size)
            guard !overflow else { return count + " · 大小超出范围" }
            total = sum
        }
        let size = total.formatted(.byteCount(style: .file))
        return count + " · " + (sizes.count < items.count ? "已知 " : "") + size
    }
}
