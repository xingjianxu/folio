import Foundation

/// Navigation is independent of the stable groups used by settings archives and themes.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "通用"
    case appearance = "外观"
    case layout = "布局与工具栏"
    case rules = "显示规则"
    case shortcuts = "快捷键"
    case pointer = "鼠标与触控板"
    case menus = "右键菜单"
    case index = "索引"
    case network = "网络连接"
    case copy = "复制"
    case configurationBackup = "配置备份"
    case libraryBackup = "数据备份"
    case profiles = "配置方案"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .layout: "rectangle.topthird.inset.filled"
        case .rules: "slider.horizontal.3"
        case .shortcuts: "keyboard"
        case .pointer: "computermouse"
        case .menus: "menubar.rectangle"
        case .index: "magnifyingglass"
        case .network: "network"
        case .copy: "doc.on.doc"
        case .configurationBackup: "macbook"
        case .libraryBackup: "externaldrive"
        case .profiles: "square.3.layers.3d"
        }
    }

    var sections: [(title: String, keys: [SettingKey])] {
        switch self {
        case .general:
            [("启动", [.restoreWindows]), ("文件浏览", [.hoverPreview, .showHidden])]
        case .appearance:
            [("外观", [.appearance, .accent]),
             ("文件列表", [.fontDesign, .fontSize, .rowHeight, .rowSpacing, .alternatingRows, .gridLines]),
             ("侧边栏", [.sidebarRowHeight, .sidebarRowSpacing, .sidebarFavorites, .sidebarPins, .sidebarRecentFiles,
                       .sidebarCollections, .sidebarLocations, .locationItems, .sidebarTree]),
             ("主题", [.reduceMotion])]
        case .layout:
            [("标签页栏", [.fileTabStyle]), ("工具栏", [.toolbarLabels]), ("状态栏", [.statusBarTagRules])]
        case .rules:
            [("列表样式", [.formattingEnabled, .formatting]), ("文件可见性", [.respectGitignore, .visibility])]
        case .shortcuts:
            [("快捷键", [.systemWindowVisibility, .systemCommandCenter, .chordTimeout]), ("命令绑定", [.shortcuts])]
        case .pointer:
            [("鼠标", [.pointerGestures, .pointerMappings])]
        case .menus:
            [("菜单显示", [.menuShortcuts]), ("菜单内容", [.contextMenus])]
        case .index, .network, .copy, .configurationBackup, .libraryBackup, .profiles:
            []
        }
    }

    var keys: [SettingKey] { sections.flatMap(\.keys) }

    var searchTerms: String {
        switch self {
        case .network: "网络连接 挂载 SMB FTP FTPS SFTP SSH 服务器 共享"
        case .copy: "复制 继承 标签 评分 备注 全局自定义属性"
        case .configurationBackup: "配置备份 导出 恢复 本机配置"
        case .libraryBackup: "数据备份 导出 恢复 资料库数据"
        case .profiles: "配置方案 偏好 新建 历史与交换 导入 导出 重新载入 编辑 JSON 原分组恢复"
        default: rawValue
        }
    }
}

extension SettingsStore {
    func resetPage(_ page: SettingsPage) throws {
        let keys = page.keys.filter { active.overrides[$0] != nil }
        guard !keys.isEmpty else { return }
        try update(Dictionary(uniqueKeysWithValues: keys.map { ($0, $0.definition.defaultValue) }))
    }
}

struct SettingsNavigation {
    struct Destination: Equatable {
        let page: SettingsPage
        var key: SettingKey?
    }

    private(set) var current = Destination(page: .general)
    private(set) var previous: [Destination] = []
    private(set) var next: [Destination] = []

    mutating func clearTarget() {
        current.key = nil
    }

    mutating func visit(_ page: SettingsPage, key: SettingKey? = nil) {
        let destination = Destination(page: page, key: key)
        guard destination != current else { return }
        previous.append(current)
        current = destination
        next.removeAll()
    }

    mutating func back() {
        guard let destination = previous.popLast() else { return }
        next.append(current)
        current = destination
    }

    mutating func forward() {
        guard let destination = next.popLast() else { return }
        previous.append(current)
        current = destination
    }
}
