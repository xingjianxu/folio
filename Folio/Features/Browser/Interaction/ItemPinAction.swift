import Foundation

/// Resolve explicit menu targets or the keyboard selection as one complete batch.
@MainActor
struct ItemPinAction {
    private enum Target {
        case directory(DirectoryPinScope, [BrowserItem])
        case collection(FileInformation, String, [FolioCollectionEntry])
    }

    private let target: Target
    let pin: Bool
    var title: String { pin ? "置顶" : "取消置顶" }
    var symbol: String { pin ? "pin" : "pin.slash" }

    init?(in browser: BrowserState, items: [BrowserItem]? = nil) {
        guard browser.selectionIsCurrent, browser.resultSelection == nil,
              browser.flatOptions == nil, !browser.showsRecentFiles else { return nil }
        let selection = items ?? browser.selectedItems
        guard !selection.isEmpty, items != nil || selection.count == browser.selectedIDs.count else { return nil }

        if let id = browser.collectionID {
            guard !browser.savingCollectionPins, let library = browser.localFiles?.context.information,
                  let directory = browser.directory, directory.collection?.collection.id == id else { return nil }
            let members = selection.compactMap { directory.collectionItems[$0.id]?.reference }
            guard members.count == selection.count, members.allSatisfy({ $0.origin == .manual || $0.origin == .both })
            else { return nil }
            target = .collection(library, id, members)
            pin = !members.allSatisfy { browser.isPinned($0) }
        } else {
            guard let scope = browser.pinScope, selection.allSatisfy({ item in
                (!browser.outlineActive || browser.outlineParent(of: item.id) == nil) &&
                    (!browser.isLive || item.resource?.id.source == scope.source)
            }) else { return nil }
            let pins = browser.pinStore.snapshot(for: scope)
            target = .directory(scope, selection)
            pin = !selection.allSatisfy { pins.isPinned($0.id) }
        }
    }

    func perform(in browser: BrowserState) {
        switch target {
        case let .directory(scope, items):
            do {
                var pins = browser.pinStore.snapshot(for: scope)
                for item in items {
                    if pin {
                        let resource = try item.resource.map(SavedResource.init)
                        pins.entries[item.id] = .init(pin: .init(name: item.name, resource: resource))
                    } else {
                        pins.entries[item.id] = nil
                    }
                }
                try browser.pinStore.save(pins, for: scope)
            } catch {
                browser.pinError = error.localizedDescription
            }
        case let .collection(library, id, members):
            browser.savingCollectionPins = true
            Task {
                defer { browser.savingCollectionPins = false }
                do {
                    let pins = try await library.setPinned(pin, members: members, in: id)
                    if browser.collectionID == id { browser.observedCollectionPins = (id, pins) }
                } catch {
                    browser.pinError = error.localizedDescription
                }
            }
        }
    }
}
