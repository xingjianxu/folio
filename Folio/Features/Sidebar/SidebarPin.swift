import Foundation

/// A sidebar row can represent several pins of the same file. Two files with
/// equal display names still have different native addresses and identities.
struct SidebarPin: Identifiable, Sendable {
    enum Origin: Hashable, Sendable {
        case directory(ManualOrderScope, String)
        case collection(String, String)
    }

    enum ID: Hashable, Sendable {
        case file(FolioActionSource)
        case unresolved(Origin)
    }

    let name: String
    let resource: SavedResource?
    private var origins: [Origin]

    init(name: String, resource: SavedResource?, origin: Origin) {
        self.name = name
        self.resource = resource
        origins = [origin]
    }

    var id: ID { resource.map { .file($0.reference) } ?? .unresolved(origins[0]) }

    var path: String {
        if let resource { return String(decoding: resource.location.address.local.path, as: UTF8.self) }
        if case let .directory(.directory(_, _, path), _) = origins[0] { return path }
        return name
    }

    static func merged(_ pins: [Self]) -> [Self] {
        var rows: [ID: Self] = [:]
        for pin in pins {
            if rows[pin.id] == nil {
                rows[pin.id] = pin
            } else {
                rows[pin.id]?.origins += pin.origins
            }
        }
        return rows.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    @MainActor
    func activate(in browser: BrowserState, reveal: Bool, opener: any SystemFileOpening = SystemFileOpener()) async throws {
        if !browser.isLive, case let .directory(.directory(_, _, path), item) = origins[0] {
            guard browser.navigate(to: BrowserLocation(id: path)) else { throw DirectoryFailure(.stale) }
            browser.select([item], focus: item)
            browser.revealID = item
            return
        }
        guard let resource, let files = browser.localFiles else { throw DirectoryFailure(.stale) }
        let current = try await files.context.information.resource(resource.reference)
        try Task.checkCancellation()
        if reveal {
            browser.archive = nil
            guard browser.locateReferencedResource(current) else { throw DirectoryFailure(.stale) }
        } else if current.browserKind == .directory {
            browser.navigate(to: BrowserLocation(resource.location), expecting: resource)
        } else {
            let item = LocalDirectorySource.item(.with { $0.resource = current })
            _ = try await opener.open(item.localURL(from: files.context.source), with: nil)
        }
    }

    @MainActor
    func unpin(in browser: BrowserState) async throws {
        for origin in origins {
            switch origin {
            case let .directory(scope, id):
                let store = browser.manualOrderStore
                var snapshot = store.snapshot(for: scope)
                snapshot.setPinned(false, for: id)
                store.save(snapshot, for: scope)
            case let .collection(album, member):
                guard let files = browser.localFiles else { throw DirectoryFailure(.stale) }
                try await files.collections.changeMember(member, in: album, to: .unpin)
            }
        }
    }
}

extension FileInformation {
    /// Read just the pinned records. Do not enumerate dynamic collections or
    /// stat every file in the library on each catalog revision.
    func sidebarPins(in workspace: UUID) throws -> [SidebarPin] {
        try open()
        var pins: [SidebarPin] = []
        for album in catalog.albums where album.workspace == nil || album.workspace == workspace.uuidString {
            for member in album.pinned where catalog.isMember(member, of: album.record.id) {
                let file = catalog.files[member]
                let saved = file.flatMap { $0.pending ? nil : try? SavedResource($0.resource) }
                pins.append(SidebarPin(name: file?.resource.displayName ?? "文件不可用", resource: saved,
                                       origin: .collection(album.record.id, member)))
            }
        }
        return pins
    }
}

extension ManualOrderStore {
    func sidebarPins(for source: FolioSourceKey?) -> [SidebarPin] {
        let source = source ?? FolioSourceKey(instanceID: "sample", sourceID: "sample")
        return pinnedDirectories(for: source).flatMap { scope, snapshot in
            snapshot.entries.compactMap { id, entry in
                guard entry.isPinned else { return nil }
                return SidebarPin(name: entry.pin?.name ?? "文件不可用", resource: entry.pin?.resource,
                                  origin: .directory(scope, id))
            }
        }
    }

    /// Old snapshots only stored item IDs. Match those IDs in their original
    /// directories off the main thread, then merge with any intervening edits.
    @MainActor
    func restoreLegacyPins(for source: FolioSourceKey) async {
        for (scope, snapshot) in pinnedDirectories(for: source) {
            let missing = Set(snapshot.entries.compactMap { $0.value.isPinned && $0.value.pin == nil ? $0.key : nil })
            guard !missing.isEmpty, case let .directory(_, _, path) = scope, path.hasPrefix("/") else { continue }
            let matches = await Self.resolve(missing, in: URL(filePath: path, directoryHint: .isDirectory), source: source)
            guard !Task.isCancelled else { return }
            var current = self.snapshot(for: scope)
            for (id, pin) in matches where current.isPinned(id) && current.entries[id]?.pin == nil {
                current.entries[id]?.pin = pin
            }
            if !matches.isEmpty { save(current, for: scope) }
        }
    }

    @concurrent
    private static func resolve(_ ids: Set<String>, in directory: URL,
                                source: FolioSourceKey) async -> [String: ManualOrderEntry.Pin] {
        var matches: [String: ManualOrderEntry.Pin] = [:]
        guard let children = try? LocalFiles.children(of: directory) else { return [:] }
        for child in children {
            if Task.isCancelled || matches.count == ids.count { break }
            guard let file = try? LocalFiles.resource(at: child, source: source, rememberLocation: false) else { continue }
            let item = LocalDirectorySource.item(.with { $0.resource = file })
            guard ids.contains(item.id), let saved = try? SavedResource(file) else { continue }
            matches[item.id] = .init(name: item.name, resource: saved)
        }
        return matches
    }
}
