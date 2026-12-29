import Foundation

/// Preserve every selected identity, including descendants covered by a selected
/// folder. Validate the complete selection, then submit only its outermost rows.
struct FileOperationBatch {
    static let stale = "所选项目已更改或失效，请刷新后重新选择。"
    let selected: [BrowserItem]
    let roots: [BrowserItem]
    private let parents: [Data: FolioResource]

    init(_ selected: [BrowserItem], in browser: BrowserState) {
        self.selected = selected
        guard browser.outlineActive else {
            roots = selected
            parents = [:]
            return
        }
        roots = Self.outermost(selected)
        var folders: [Data: FolioResource] = [:]
        for item in selected {
            if let parent = browser.parentDirectory(of: item) {
                folders[parent.address.local.path] = parent
            }
        }
        parents = folders
    }

    /// Compare complete native path components, never display names or
    /// unbounded string prefixes (e.g. "/design" and "/design-old").
    static func outermost(_ items: [BrowserItem]) -> [BrowserItem] {
        guard items.count > 1 else { return items }
        let folders = Set(items.compactMap { item -> Data? in
            guard let resource = item.resource, resource.address.local.kind == .directory else { return nil }
            return resource.address.local.path
        })
        guard !folders.isEmpty else { return items }
        return items.filter { item in
            guard let path = item.resource?.address.local.path else { return true }
            return !hasAncestor(of: path, in: folders)
        }
    }

    static func hasAncestor(of path: Data, in folders: Set<Data>) -> Bool {
        var parent = path[...]
        while let slash = parent.lastIndex(of: 0x2F), slash > parent.startIndex {
            parent = parent[..<slash]
            if folders.contains(parent) { return true }
        }
        return false
    }

    var origins: [FolioResource] {
        let paths = Set(roots.compactMap { item -> Data? in
            guard let path = item.resource?.address.local.path, let slash = path.lastIndex(of: 0x2F) else { return nil }
            return Data(path.prefix(max(1, slash)))
        })
        return paths.compactMap { parents[$0] }
    }

    func matches(_ browser: BrowserState) -> Bool {
        browser.selectionIsCurrent && browser.selectedIDs.count == selected.count &&
            browser.selectedItems.elementsEqual(selected) { $0.id == $1.id && $0.resource == $1.resource }
    }

    /// Ordinary single-folder operations retain their existing identity checks.
    /// An expanded selection can contain suppressed children or several delete
    /// groups. Check those, too, before the first job can be accepted.
    @MainActor
    func validate(in browser: BrowserState) async throws {
        guard matches(browser) else { throw ActionFailure.rejected(Self.stale) }
        guard !parents.isEmpty else { return }
        guard let localFiles = browser.localFiles else {
            throw ActionFailure.rejected(Self.stale)
        }
        let fresh = try await Self.resolve(selected, source: localFiles.context.source, page: localFiles.page)
        guard matches(browser), fresh.selections.allSatisfy({ group in
            parents[group.origin.address.local.path]?.id == group.origin.id
        }) else { throw ActionFailure.rejected(Self.stale) }
    }

    @MainActor
    static func resolve(_ items: [BrowserItem], source: FolioSourceKey,
                        page: TransferSources.Page) async throws -> TransferSources.Resolved {
        do {
            let files = try TransferSources(sources: items.map { item in
                guard let resource = item.resource else { throw DirectoryFailure(.stale) }
                return .reference(try SavedResource(resource))
            })
            let live = try await files.resolve(in: source, page: page)
            guard live.items.elementsEqual(items, by: {
                $0.resource?.capabilities == $1.resource?.capabilities
            }) else { throw DirectoryFailure(.stale) }
            return live
        } catch {
            try Task.checkCancellation()
            throw ActionFailure.rejected(stale)
        }
    }
}
