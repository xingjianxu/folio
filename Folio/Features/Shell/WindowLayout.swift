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
    private var reopenedInspectors: Set<TaskTab.ID> = []

    mutating func resize(to width: Width) {
        guard self.width != width else { return }
        self.width = width
        reopenedInspectors.removeAll()
    }

    func showsInspector(for task: TaskTab) -> Bool {
        task.isInspectorPresented && (width == .regular || reopenedInspectors.contains(task.id))
    }

    mutating func setInspector(_ presented: Bool, for task: TaskTab) {
        // An automatic dismissal can also write back through the native inspector binding.
        guard showsInspector(for: task) != presented else { return }
        task.isInspectorPresented = presented
        if presented && width != .regular {
            reopenedInspectors.insert(task.id)
        } else {
            reopenedInspectors.remove(task.id)
        }
    }
}
