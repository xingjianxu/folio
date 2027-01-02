import Foundation
import Observation

/// Commands, the popover and docked or floating panels in one window share
/// their destination. Other windows see the same saved entries, not this cursor.
@MainActor @Observable
final class ShelfSession {
    let store: ShelfStore
    let window: WindowSession
    var showsPopover = false
    var transfer: ShelfTransfer?
    var error: String?
    var savedCollections: [UUID: ShelfCollectionSave.Saved] = [:]
    private var selection: UUID?
    private(set) var focus: UUID?
    private(set) var revision = 0

    init(store: ShelfStore, window: WindowSession) {
        self.store = store
        self.window = window
    }

    var shelves: [SavedShelf] { store.visible(in: window.space) }
    var current: SavedShelf {
        let visible = shelves
        // The store always retains at least one global shelf.
        return visible.first { $0.id == selection } ?? visible[0]
    }

    func select(_ id: UUID) {
        selection = id
        focus = nil
        error = nil
    }

    func reveal(_ row: UUID?) {
        focus = row
        revision += 1
        error = nil
    }

    func change(_ action: () async throws -> Void) async {
        do {
            try await action()
            error = nil
        } catch ShelfStore.Failure.invalidGroupName {
            self.error = "请使用其他分组名称。"
        } catch ShelfStore.Failure.missingGroup {
            self.error = "分组已删除，请重新选择。"
        } catch ShelfStore.Failure.missingEntry {
            self.error = "暂存项目已移除，请重新选择。"
        } catch {
            self.error = "无法更新暂存区，请检查位置与写入权限。"
        }
    }

    static func canCollect(from browser: BrowserState, items: [BrowserItem]? = nil) -> Bool {
        guard !PaneTransfer.unavailable(browser),
              let source = browser.currentLocation?.fileLocation?.source, source.sourceID == "local",
              browser.localFiles?.context.source == source else { return false }
        let rows = items ?? browser.selectedItems
        // Never collect just the loaded pages of a result-set selection.
        guard !rows.isEmpty, items != nil || (browser.resultSelection == nil && rows.count == browser.selectedCount)
        else { return false }
        return rows.allSatisfy { $0.resource?.id.source == source }
    }

    func collect(_ items: [BrowserItem], into shelf: UUID, in space: SpaceConfiguration) async {
        await change {
            let resources = try items.map {
                guard let resource = $0.resource else { throw DirectoryFailure(.stale) }
                return resource
            }
            let (duplicate, last) = try await store.edit(shelf, in: space) { draft in
                let existing = Set(draft.entries.map(\.id))
                let rows = try draft.collect(resources)
                return (rows.first(where: existing.contains), rows.last)
            }
            guard window.space.id == space.id, current.id == shelf else { return }
            reveal(duplicate ?? last)
            if duplicate != nil {
                let layout = window.workspace.layout
                let visible = layout.root.leaves.contains { leaf in
                    guard case let .tool(tool) = leaf else { return false }
                    return tool.content == .shelf && (tool.isFloating || !layout.isMaximized)
                }
                if !visible { showsPopover = true }
            }
        }
        if error != nil { showsPopover = true }
    }

    func drop(_ files: TransferSources, using localFiles: LocalDirectorySource) async {
        let shelf = current.id
        let space = window.space
        let source = localFiles.context.source
        do {
            let batch = try await files.resolve(in: source, page: localFiles.page)
            guard !Task.isCancelled, window.space.id == space.id, current.id == shelf,
                  localFiles.context.source == source else { return }
            await collect(batch.items, into: shelf, in: space)
        } catch {
            self.error = "无法加入暂存区，请检查文件是否仍可用。"
        }
    }

    /// Resolve the native address without trusting any cached permissions.
    /// SavedShelf.resolve compares the returned resource with the saved identity,
    /// so a new object at this address is marked changed, never handed to Quick Look.
    func preview(_ entry: SavedShelf.Entry, in shelf: UUID, using localFiles: LocalDirectorySource) async -> URL? {
        let source = localFiles.context.source
        guard entry.source.location.source == source else { return nil }
        let files = TransferSources(sources: [.localFile(entry.source.location.address.local.path)])
        let item = try? await files.resolve(in: source, page: localFiles.page).items.first
        guard !Task.isCancelled, current.id == shelf, localFiles.context.source == source else { return nil }
        do {
            let resolved = try await store.edit(shelf, in: window.space) {
                try $0.resolve(entry.id, current: item?.resource)
            }
            guard resolved != nil, !Task.isCancelled, current.id == shelf else { return nil }
            let current = try await entry.source.previewItem(using: localFiles)
            guard !Task.isCancelled, self.current.id == shelf, current.resource?.capabilities.read == true else { return nil }
            return try current.localURL(from: source)
        } catch {
            return nil
        }
    }
}
