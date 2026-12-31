import Foundation
import Observation

extension Favorite.Target {
    // Preserve old records on round trips without launching anything from saved data.
    var unsupported: Bool {
        switch self {
        case .application, .url, .command: true
        default: false
        }
    }

    func matchesFile(_ file: FolioResource?) -> Bool {
        guard case let .file(saved) = self, let file else { return false }
        return saved.matches(file) && file.address.local.kind == .file && file.capabilities.read
    }

    var symbol: String {
        switch self {
        case .application, .url, .command: "nosign"
        case .group: "folder.fill"
        case .file: "doc"
        case .search(_, nil): "magnifyingglass"
        case .collection(_, nil): "square.stack"
        case .directoryView, .collection, .search: "rectangle.stack"
        default: "folder"
        }
    }

    var location: BrowserLocation? {
        switch self {
        case .location(let resource), .directoryView(let resource, _): BrowserLocation(resource.location)
        case .collection(let location, _): location
        default: nil
        }
    }

    var viewID: UUID? {
        switch self {
        case .directoryView(_, let id): id
        case .collection(_, let id), .search(_, let id): id
        default: nil
        }
    }

    @MainActor
    func resolveView(for source: FileViewSource, in views: SavedViewStore) throws -> NamedFileView? {
        guard let viewID else { return nil }
        guard let view = views.namedViews(for: source).first(where: { $0.id == viewID }) else {
            throw FavoriteStore.Failure.invalidTarget
        }
        return view
    }

    @MainActor
    func resolveSearch(for source: FolioSourceKey, in views: SavedViewStore) throws -> (SavedSearch, NamedFileView?) {
        guard case .search(let id, _) = self,
              let search = views.searches(for: source).first(where: { $0.id == id }) else {
            throw FavoriteStore.Failure.invalidTarget
        }
        _ = try search.draft.makeRequest(source: source, currentPath: search.currentPath)
        return (search, try resolveView(for: .search(id), in: views))
    }
}

@MainActor @Observable
final class FavoritePresentation {
    var message: String?
    @ObservationIgnored var pointerInside: Set<FavoriteSurface> = []

    func open(_ entry: Favorite, in browser: BrowserState, space: SpaceConfiguration,
              store: FavoriteStore, commands: CommandPresentation) {
        guard store.contains(entry, in: space) else { return }
        guard !entry.target.unsupported else {
            message = "当前版本不支持打开此类旧版收藏。可以保留或移除此收藏。"
            return
        }
        let navigation = FavoriteNavigation(entry: entry, space: space, store: store, presentation: self)
        guard let source = browser.localFiles?.context.source else {
            message = "资料库尚未就绪。"
            return
        }
        do {
            if case .file = entry.target {
                Task { await navigation.revealFile(in: browser) }
            } else if case .search = entry.target {
                let (search, view) = try entry.target.resolveSearch(for: source, in: .shared)
                guard var sheet = SearchPresentation(browser: browser, term: search.draft.term),
                      sheet.source == source else { throw FavoriteStore.Failure.invalidTarget }
                sheet.savedSearch = search
                sheet.initialView = view
                commands.search = sheet
                try? store.setUnavailable(false, for: entry.id)
            } else {
                guard let location = entry.target.location, location.fileLocation?.source == source else {
                    throw FavoriteStore.Failure.invalidTarget
                }
                _ = try entry.target.resolveView(for: .location(location), in: .shared)
                browser.navigate(to: location, favorite: navigation)
            }
        } catch {
            navigation.failed()
        }
    }
}

/// Validate the actual result before committing a visit. A separate probe and
/// a second unguarded navigation could open a replacement at the same path.
@MainActor
struct FavoriteNavigation {
    let entry: Favorite
    let space: SpaceConfiguration
    let store: FavoriteStore
    let presentation: FavoritePresentation
    var views = SavedViewStore.shared

    func revealFile(in browser: BrowserState) async {
        guard case .file(let saved) = entry.target, let files = browser.localFiles else { return }
        let location = browser.currentLocation
        let request = browser.requestID
        let archive = browser.archive
        let file = try? await files.context.information.resource(saved.reference)
        guard !Task.isCancelled, store.contains(entry, in: space), browser.currentLocation == location,
              browser.requestID == request, browser.archive === archive else { return }
        guard let file, entry.target.matchesFile(file),
              browser.locateReferencedResource(file) else { return failed() }
        browser.archive = nil
        try? store.setUnavailable(false, for: entry.id)
    }

    func checkCollection(in localFiles: LocalDirectorySource?) async throws {
        guard case .collection(let location, _) = entry.target else { return }
        guard let id = location.collectionID, let localFiles,
              try await localFiles.collections.list(workspaceID: space.id).contains(where: { $0.id == id }) else {
            throw FavoriteStore.Failure.invalidTarget
        }
    }

    func validate(_ directory: BrowserDirectory) throws {
        let location = directory.location
        guard location == entry.target.location,
              store.contains(entry, in: space) else {
            throw FavoriteStore.Failure.invalidTarget
        }
        switch entry.target {
        case .location(let reference), .directoryView(let reference, _):
            guard let resource = directory.resource, reference.matches(resource), resource.capabilities.list else {
                throw FavoriteStore.Failure.invalidTarget
            }
        case .collection:
            guard let id = location.collectionID, directory.collection?.collection.id == id else {
                throw FavoriteStore.Failure.invalidTarget
            }
        default: throw FavoriteStore.Failure.invalidTarget
        }
        _ = try entry.target.resolveView(for: .location(location), in: views)
    }

    func opened(in browser: BrowserState) {
        if let id = entry.target.viewID {
            let ordinary = browser.namedViewID == nil ? browser.viewConfiguration : browser.ordinaryView
            guard browser.restoreView(id, from: views) else { return failed() }
            browser.ordinaryView = ordinary
            browser.namedViewID = id
        }
        try? store.setUnavailable(false, for: entry.id)
    }

    func failed() {
        try? store.setUnavailable(true, for: entry.id)
        presentation.message = "收藏已失效。目标可能已更改，或当前无权访问。"
    }
}
