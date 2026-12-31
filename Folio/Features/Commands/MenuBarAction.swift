import Foundation

enum MenuBarAction: Codable, Equatable {
    case main, favorites, shelf, recent, settings, inbox, jobs
    case networkVolume(UUID)
    case message(instance: String, id: Int64, job: String)
}

enum MenuBarSection: String, CaseIterable, Identifiable {
    case jobs, inbox, favorites, shelf, recent, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .jobs: "后台任务"
        case .inbox: "消息中心"
        case .favorites: "快速收藏"
        case .shelf: "暂存区"
        case .recent: "最近位置"
        case .settings: "设置…"
        }
    }

    var icon: String {
        switch self {
        case .jobs: "list.bullet.rectangle"
        case .inbox: "bell"
        case .favorites: "star"
        case .shelf: "tray"
        case .recent: "clock"
        case .settings: "gearshape"
        }
    }

    var action: MenuBarAction {
        switch self {
        case .jobs: .jobs
        case .inbox: .inbox
        case .favorites: .favorites
        case .shelf: .shelf
        case .recent: .recent
        case .settings: .settings
        }
    }
}

struct MenuBarLayout {
    private(set) var order: [MenuBarSection]
    var hidden: Set<MenuBarSection>

    init(order: [String] = [], hidden: [String] = []) {
        var seen = Set<MenuBarSection>()
        self.order = (order.compactMap(MenuBarSection.init) + MenuBarSection.allCases)
            .filter { seen.insert($0).inserted }
        self.hidden = Set(hidden.compactMap(MenuBarSection.init))
    }

    var visible: [MenuBarSection] { order.filter { !hidden.contains($0) } }

    mutating func move(_ item: MenuBarSection, by delta: Int) {
        guard let index = order.firstIndex(of: item), order.indices.contains(index + delta) else { return }
        order.swapAt(index, index + delta)
    }
}
