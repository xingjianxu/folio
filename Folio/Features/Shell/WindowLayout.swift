import Foundation

struct WindowLayout {
    enum Width {
        case regular, compact, floatingSidebar, focusedPane

        init(_ width: CGFloat) {
            switch width {
            case ..<560: self = .focusedPane
            case ..<700: self = .floatingSidebar
            case ..<840: self = .compact
            default: self = .regular
            }
        }

        var floatsSidebar: Bool { self == .floatingSidebar || self == .focusedPane }
    }

    private(set) var width: Width = .compact
    private var reopenedInspectors: Set<UUID> = []

    mutating func resize(to width: Width) {
        guard self.width != width else { return }
        self.width = width
        reopenedInspectors.removeAll()
    }

    func showsInspector(for workspace: WorkspaceState) -> Bool {
        workspace.isInspectorPresented && (width == .regular || reopenedInspectors.contains(workspace.spaceID))
    }

    mutating func setInspector(_ presented: Bool, for workspace: WorkspaceState) {
        // An automatic dismissal can also write back through the native inspector binding.
        guard showsInspector(for: workspace) != presented else { return }
        workspace.isInspectorPresented = presented
        if presented && width != .regular {
            reopenedInspectors.insert(workspace.spaceID)
        } else {
            reopenedInspectors.remove(workspace.spaceID)
        }
    }
}
