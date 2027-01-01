import Foundation

// A file path may not round-trip through a display string. Keep its native
// bytes and source together, including in the back and forward stacks.
extension BrowserLocation: Codable {
    private enum Address: Codable {
        case file(FolioLocation)
        case sample(String)
    }

    init(from decoder: Decoder) throws {
        switch try Address(from: decoder) {
        case .sample(let id):
            self.init(id: id)
        case .file(let location):
            try location.validate()
            let decoded = BrowserLocation(location)
            guard location.address.local.kind == .directory || decoded.collectionID != nil || decoded.isRecentFiles else {
                throw InvalidBrowse.address
            }
            self = decoded
        }
    }

    func encode(to encoder: Encoder) throws {
        if let fileLocation {
            try Address.file(fileLocation).encode(to: encoder)
        } else {
            try Address.sample(id).encode(to: encoder)
        }
    }
}

/// Row numbers only tell the listing which blocks to read. The fresh result
/// must contain the saved IDs before a selection can become actionable.
struct SavedSelection: Codable {
    var ids: Set<BrowserItem.ID>
    var focus: BrowserItem.ID?
    var row: Int
    var hints: [Int]
}

struct SavedBrowser: Codable {
    let location: BrowserLocation
    let reference: SavedResource?
    let back: [BrowserLocation]
    let forward: [BrowserLocation]
    let ascending: Bool
    let showsHidden: Bool
    let anchor: BrowserItem.ID?
    let selection: SavedSelection
    let beforeFilter: SavedSelection?
    var filter: String
    let quickFind: Bool
    let syntax: Int
    let caseSensitive: Bool
    let multipleTerms: Bool
    let filterFolders: Bool
    var sort: SortSpec? = nil

    var options: BrowserFilterOptions {
        BrowserFilterOptions(
            syntax: FolioNameQuery.Syntax.allCases.first { $0.rawValue == syntax } ?? .fuzzy,
            caseSensitive: caseSensitive, multipleTerms: multipleTerms, filterFolders: filterFolders
        )
    }
}
