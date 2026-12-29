import Foundation

/// Shared by all windows. Paths, tabs and selections belong to the individual window.
struct SpaceConfiguration: Codable, Identifiable, Equatable {
    enum FavoriteScope: String, Codable {
        case global, space, combined
    }

    static let shortcuts = (1...9).map { "⌃⌘\($0)" }

    let id: UUID
    var name: String
    var color: String
    var icon: String
    // Interpret old numeric slots without rewriting an independent window file.
    var shortcut: String?
    var effectiveShortcut: String? {
        get {
            guard let shortcut else { return nil }
            if (1...9).contains(where: { shortcut == "⌘\($0)" }) { return "⌃" + shortcut }
            return shortcut
        }
        set { shortcut = newValue }
    }
    var group: TabGroup?
    private var pinned: Bool?
    var isPinned: Bool {
        get { pinned == true }
        set { pinned = newValue ? true : nil }
    }

    var favoriteScope: FavoriteScope
    private var selectionMode: BrowserSelectionMode?
    var defaultSelection: BrowserSelectionMode {
        get { selectionMode ?? .standard }
        set { selectionMode = newValue }
    }

    init(name: String = "默认空间", color: String = "blue", icon: String = "square.stack.3d.up",
         shortcut: String? = nil, favoriteScope: FavoriteScope = .combined) {
        id = UUID()
        self.name = name
        self.color = color
        self.icon = icon
        self.shortcut = shortcut
        self.favoriteScope = favoriteScope
    }

    /// The root determines the scope for its entire subtree. In combined
    /// mode, adding a new root keeps the existing global favorite behavior.
    func includesFavorite(root: Favorite) -> Bool {
        switch favoriteScope {
        case .global: root.workspaceID == nil
        case .space: root.workspaceID == id
        case .combined: root.workspaceID == nil || root.workspaceID == id
        }
    }

    var newFavoriteWorkspaceID: UUID? { favoriteScope == .space ? id : nil }
}
