import SwiftUI

/// Capture the identity shown when a menu opens, independently of keyboard focus.
struct FavoriteResource: Equatable {
    let saved: SavedResource
    let name: String

    @MainActor
    static func directory(in browser: BrowserState) -> Self? {
        guard browser.archive == nil, browser.failedLocation == nil, browser.errorMessage == nil else { return nil }
        // A restored background tab may not have loaded its first listing yet.
        if browser.directory == nil, let saved = browser.savedBrowser,
           let reference = saved.reference, reference.location.address.local.kind == .directory,
           saved.location == BrowserLocation(reference.location), let name = browser.tabTitle {
            return Self(saved: reference, name: name)
        }
        guard browser.requestID == nil, let directory = browser.directory,
              let resource = directory.resource, resource.address.local.kind == .directory,
              resource.capabilities.list, let reference = try? SavedResource(resource) else { return nil }
        return Self(saved: reference, name: directory.name)
    }

    @MainActor
    static func keyboardTarget(in browser: BrowserState) -> Self? {
        guard browser.selectionIsCurrent else { return nil }
        switch browser.selectedCount {
        case 0: return directory(in: browser)
        case 1:
            if browser.resultSelection == nil { return selection(in: browser)?.first }
            guard let row = browser.selectedPositions.first, let item = browser.item(at: row) else { return nil }
            return selection(in: browser, items: [item])?.first
        default: return nil
        }
    }

    @MainActor
    static func selection(in browser: BrowserState, items: [BrowserItem]? = nil) -> [Self]? {
        guard browser.archive == nil, browser.selectionIsCurrent, items != nil || browser.resultSelection == nil,
              let source = browser.localFiles?.context.source else { return nil }
        let selection = items ?? browser.selectedItems
        guard !selection.isEmpty, items != nil || selection.count == browser.selectedIDs.count else { return nil }
        var resources: [Self] = []
        for item in selection {
            guard let resource = item.resource, resource.id.source == source,
                  let reference = try? SavedResource(resource) else { return nil }
            switch resource.address.local.kind {
            case .directory where resource.capabilities.list, .file where resource.capabilities.read: break
            default: return nil
            }
            resources.append(Self(saved: reference, name: item.name))
        }
        return resources
    }
}

enum FavoriteChange {
    case add, remove

    var title: String { self == .add ? "收藏" : "取消收藏" }
    var symbol: String { self == .add ? "star" : "star.slash" }
}

extension EnvironmentValues {
    @Entry var favoriteDestination: FavoriteDestination?
}

@MainActor
struct FavoriteDestination {
    let store: FavoriteStore
    let space: SpaceConfiguration
    let presentation: FavoritePresentation

    func change(for resource: FavoriteResource) -> FavoriteChange {
        store.change(for: resource, in: space)
    }

    func toggle(_ resource: FavoriteResource, expecting change: FavoriteChange? = nil) {
        do {
            try store.toggle(resource, in: space, expecting: change)
        } catch {
            presentation.message = "无法保存收藏，请重试。"
        }
    }

    func add(_ resources: [FavoriteResource]) {
        do {
            try store.add(resources, in: space)
        } catch {
            presentation.message = "无法保存收藏，请重试。"
        }
    }
}
