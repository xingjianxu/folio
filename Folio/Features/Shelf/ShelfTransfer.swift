import Foundation

/// The active pane provides a library and a starting folder for
/// the picker. Neither its visible rows nor its selection are transfer inputs.
@MainActor
struct ShelfTransfer: Identifiable, TransferPlan {
    let id = UUID()
    let kind: TransferKind
    let fixedDestination: FolioResource?
    let pickerOrigin: FolioResource?
    let allowPickerOrigin = true
    private let shelf: SavedShelf
    private let files: TransferSources
    private let store: ShelfStore
    private let window: WindowSession
    private let browser: BrowserState
    private let target: BrowserState?

    var localFiles: LocalDirectorySource? { browser.localFiles }
    var count: Int { shelf.entries.count }
    var summary: String {
        shelf.entries.prefix(2).map(\.name).joined(separator: "、") + (count > 2 ? "…" : "")
    }
    var origin: String {
        let name = shelf.name == "暂存区" ? shelf.name : "暂存区「\(shelf.name)」"
        return name + " · 全部原件"
    }

    static func unavailableReason(in session: ShelfSession) -> String? {
        let layout = session.window.workspace.selectedTab.layout
        let browser = layout.activePane.browser
        let shelf = session.current
        guard !shelf.entries.isEmpty else { return "暂存区为空。" }
        guard !PaneTransfer.unavailable(browser), let source = browser.localFiles?.context.source else {
            return "当前目录不可用，请重新加载。"
        }
        guard shelf.entries.allSatisfy({ $0.source.location.source.instanceID.utf8.elementsEqual(source.instanceID.utf8) })
        else { return "不能跨资料库传输，请只保留当前资料库的引用。" }
        guard source.sourceID == "local", shelf.entries.allSatisfy({ $0.source.location.source == source }) else {
            return "仅支持当前资料库的本机文件。"
        }
        if let problem = layout.lockedTargetProblem { return problem }
        if let target = layout.targetPane?.browser {
            guard !PaneTransfer.unavailable(target), let folder = target.directory?.resource,
                  folder.id.source.instanceID.utf8.elementsEqual(source.instanceID.utf8),
                  folder.id.source == source, folder.capabilities.write else {
                return "请选择当前资料库中的可写目标文件夹。"
            }
        }
        return nil
    }

    init?(_ kind: TransferKind, in session: ShelfSession) {
        guard Self.unavailableReason(in: session) == nil else { return nil }
        self.kind = kind
        shelf = session.current
        files = TransferSources(sources: shelf.entries.map { .reference($0.source, shelfItemName: $0.name) })
        store = session.store
        window = session.window
        let layout = session.window.workspace.selectedTab.layout
        browser = layout.activePane.browser
        target = layout.targetPane?.browser
        fixedDestination = target?.directory?.resource
        pickerOrigin = target == nil ? browser.directory?.resource : nil
    }

    func problem(destination: FolioResource?) -> String? {
        let layout = window.workspace.selectedTab.layout
        guard layout.activePane.browser === browser, layout.targetPane?.browser === target,
              layout.lockedTargetProblem == nil, !PaneTransfer.unavailable(browser),
              let source = localFiles?.context.source else {
            return "资料库或面板已更改，请重新选择。"
        }
        guard let current = store.visible(in: window.space).first(where: { $0.id == shelf.id }),
              current.entries.elementsEqual(shelf.entries, by: { $0.id == $1.id && $0.source == $1.source }) else {
            return "暂存区内容已更改，请重新确认。"
        }
        guard let destination else { return "请选择目标文件夹。" }
        guard source.instanceID.utf8.elementsEqual(destination.id.source.instanceID.utf8),
              source == destination.id.source, destination.capabilities.write,
              destination.address.local.kind == .directory else {
            return "请选择当前资料库中的可写目标文件夹。"
        }
        if let reason = PaneTransfer.targetProblem(target, expected: fixedDestination, destination: destination) {
            return reason
        }
        for file in files.sources {
            do {
                if try file.parentPath(in: source) == destination.address.local.path {
                    return "目标是暂存项目的原文件夹，请重新选择。"
                }
            } catch { return error.localizedDescription }
        }
        return nil
    }

    func submit(to destination: FolioResource, timing: TransferTiming = .deferred) async throws {
        if let reason = problem(destination: destination) { throw ActionFailure.rejected(reason) }
        guard let localFiles else { throw DirectoryFailure(.stale) }
        let source = localFiles.context.source
        let action = try await files.action(kind, to: destination, in: source, page: localFiles.page)
        if let reason = problem(destination: destination) { throw ActionFailure.rejected(reason) }
        _ = try await localFiles.actions.submit(action, timing: timing)
    }
}
