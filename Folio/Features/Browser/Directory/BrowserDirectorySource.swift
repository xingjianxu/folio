import Foundation

struct BrowserLocation: Hashable, Sendable {
    let id: String
    private(set) var fileLocation: FolioLocation?

    init(id: String) { self.id = id }

    init(_ location: FolioLocation) {
        fileLocation = location
        if case let .virtual(address)? = location.address.value {
            id = [location.source.instanceID, location.source.sourceID, String(address.kind.rawValue), address.key]
                .joined(separator: ":")
        } else {
            id = location.address.local.path.base64EncodedString()
        }
    }

    func replacingPath(_ bytes: Data) -> BrowserLocation? {
        guard var location = fileLocation, case .local = location.address.value, bytes.first == 0x2F, !bytes.contains(0) else { return nil }
        location.address.local.path = bytes
        return BrowserLocation(location)
    }
}

struct BrowserDirectory {
    let location: BrowserLocation
    let name: String
    var items: [BrowserItem]
    var cursor: FolioEventCursor?
    var resource: FolioResource?
    var locatedID: BrowserItem.ID?
    var warning: String?
    var window: DirectoryWindow?
    var hiddenCount = 0
    var recentSnapshot: UUID?
    var canObserve: Bool { cursor != nil || recentSnapshot != nil }
    var collection: CollectionContents?
    var collectionItems: [BrowserItem.ID: CollectionItemInfo] = [:]
}

protocol BrowserDirectorySource {
    func directory(at location: BrowserLocation) throws -> BrowserDirectory
    func match(_ query: String, in item: BrowserItem) -> [Range<String.Index>]?
}

extension BrowserDirectorySource {
    // nil means no match. Empty queries match without highlighting.
    func match(_ query: String, in item: BrowserItem) -> [Range<String.Index>]? {
        guard !query.isEmpty else { return [] }
        return item.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]).map { [$0] }
    }
}
