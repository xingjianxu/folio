import Foundation

struct Favorite: Codable, Identifiable, Equatable {
    enum Target: Codable, Equatable {
        case group
        case separator // Decode legacy favorites.json entries only.
        case file(SavedResource)
        case location(SavedResource)
        case directoryView(SavedResource, UUID)
        case collection(BrowserLocation, viewID: UUID?)
        case search(UUID, viewID: UUID?)
        case application(SavedResource)
        case url(URL)
        case command(String)
    }

    enum Placement: String, Codable, CaseIterable {
        case sidebar, toolbar
    }

    let id: UUID
    let target: Target
    var parentID: UUID?
    var name: String
    var icon: String?
    var color: String?
    var shortcut: String?
    // Children inherit their root's workspace and their group's presentation.
    var workspaceID: UUID?
    var placements: Set<Placement> = [.sidebar]
    var isUnavailable = false

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        target = try fields.decode(Target.self, forKey: .target)
        parentID = try fields.decodeIfPresent(UUID.self, forKey: .parentID)
        name = try fields.decode(String.self, forKey: .name)
        icon = try fields.decodeIfPresent(String.self, forKey: .icon)
        color = try fields.decodeIfPresent(String.self, forKey: .color)
        shortcut = try fields.decodeIfPresent(String.self, forKey: .shortcut)
        workspaceID = try fields.decodeIfPresent(UUID.self, forKey: .workspaceID)
        isUnavailable = try fields.decode(Bool.self, forKey: .isUnavailable)

        // Only fall back to the sidebar when the retired panel was the sole placement.
        var saved = try fields.decode(Set<String>.self, forKey: .placements)
        if saved.remove("floating") != nil && saved.isEmpty { saved.insert(Placement.sidebar.rawValue) }
        placements = Set(saved.compactMap(Placement.init(rawValue:)))
        guard placements.count == saved.count else {
            throw DecodingError.dataCorruptedError(forKey: .placements, in: fields,
                                                   debugDescription: "Unknown favorite placement")
        }
    }

    init(_ target: Target, name: String, in parentID: UUID? = nil) {
        id = UUID()
        self.target = target
        self.name = name
        self.parentID = parentID
    }
}
