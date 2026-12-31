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
        case sidebar, toolbar, floating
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

    init(_ target: Target, name: String, in parentID: UUID? = nil) {
        id = UUID()
        self.target = target
        self.name = name
        self.parentID = parentID
    }
}
