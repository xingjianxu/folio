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

    let id: UUID
    let target: Target
    var parentID: UUID?
    var name: String
    var icon: String?
    var color: String?
    var shortcut: String?
    // Children inherit their root's workspace.
    var workspaceID: UUID?
    var isUnavailable = false

    // Version 1 readers require this field. Always write both surfaces on the next edit.
    private let placements = ["sidebar", "toolbar"]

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

        let saved = try fields.decode(Set<String>.self, forKey: .placements)
        guard saved.isSubset(of: placements + ["floating"]) else {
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
