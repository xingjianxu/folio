import Foundation

enum SettingGroup: String, CaseIterable {
    case general = "通用"
    case appearance = "外观"
    case layout = "空间与布局"
    case toolbar = "工具栏"
    case menus = "菜单"
    case input = "输入"
    case views = "视图"
    case rules = "规则"
}

enum SettingValue: Equatable {
    case locationItems(SidebarLocationSettings)
    case contextMenus(ContextMenuSettings)
    case pointerMappings(PointerMappings)
    case shortcuts(ShortcutOverrides)
    case formatting([FormattingRule])
    case visibility([VisibilityLayer])
    case flag(Bool)
    case choice(String)
    case integer(Int)
}

struct SettingOption: Identifiable {
    let id: String
    let title: String

    init(_ id: String, _ title: String) {
        self.id = id
        self.title = title
    }
}

struct SettingDefinition {
    enum Control {
        case locationItems
        case contextMenus
        case pointerMappings
        case shortcuts
        case formatting
        case visibility
        case toggle(Bool)
        case picker(defaultID: String, options: [SettingOption])
        case integer(defaultValue: Int, range: ClosedRange<Int>)
    }

    let group: SettingGroup
    let title: String
    let control: Control

    init(_ group: SettingGroup, _ title: String, _ control: Control) {
        self.group = group
        self.title = title
        self.control = control
    }

    var defaultValue: SettingValue {
        switch control {
        case .locationItems: .locationItems(.init())
        case .contextMenus: .contextMenus(.init())
        case .pointerMappings: .pointerMappings(.init())
        case .shortcuts: .shortcuts(.init())
        case .formatting: .formatting([])
        case .visibility: .visibility([])
        case let .toggle(value): .flag(value)
        case let .picker(id, _): .choice(id)
        case let .integer(value, _): .integer(value)
        }
    }

    func accepts(_ value: SettingValue) -> Bool {
        switch (control, value) {
        case (.locationItems, .locationItems): true
        case let (.contextMenus, .contextMenus(settings)): settings.isValid
        case (.pointerMappings, .pointerMappings): true
        case let (.shortcuts, .shortcuts(tables)): tables.isValid
        case let (.formatting, .formatting(rules)): FormattingRule.problem(in: rules) == nil
        case let (.visibility, .visibility(layers)): VisibilityLayer.problem(in: layers) == nil
        case (.toggle, .flag): true
        case let (.picker(_, options), .choice(id)): options.contains { $0.id == id }
        case let (.integer(_, range), .integer(number)): range.contains(number)
        default: false
        }
    }
}

/// Persist stable IDs, never translated labels or arbitrary connection data.
enum SettingKey: String, CaseIterable, Identifiable {
    case restoreWindows = "general.restoreWindows"
    case appearance = "appearance.mode"
    case accent = "appearance.accent"
    case fileTabStyle = "appearance.fileTabStyle"
    case fontDesign = "appearance.fontDesign"
    case fontSize = "appearance.fontSize"
    case rowHeight = "appearance.rowHeight"
    case rowSpacing = "appearance.rowSpacing"
    case sidebarRowHeight = "appearance.sidebarRowHeight"
    case sidebarRowSpacing = "appearance.sidebarRowSpacing"
    case alternatingRows = "appearance.alternatingRows"
    case gridLines = "appearance.gridLines"
    case reduceMotion = "appearance.reduceMotion"
    case sidebarFavorites = "layout.sidebarFavorites"
    case sidebarPins = "layout.sidebarPins"
    case sidebarRecentFiles = "layout.sidebarRecentFiles"
    case sidebarCollections = "layout.sidebarCollections"
    case sidebarLocations = "layout.sidebarLocations"
    case locationItems = "layout.locationItems"
    case sidebarTree = "layout.sidebarTree"
    // Keep the original archive key so existing profiles retain their visibility preference.
    case statusBarTagRules = "layout.sidebarTagRules"
    case toolbarLabels = "toolbar.showLabels"
    case contextMenus = "menus.contextMenus"
    case menuShortcuts = "menus.showShortcuts"
    case shortcuts = "input.shortcuts"
    case systemCommandCenter = "input.systemCommandCenter"
    case systemWindowVisibility = "input.systemWindowVisibility"
    case chordTimeout = "input.chordTimeoutMilliseconds"
    case pointerGestures = "input.pointerGestures"
    case pointerMappings = "input.pointerMappings"
    case hoverPreview = "views.hoverPreview"
    case showHidden = "views.showHidden"
    case formattingEnabled = "rules.formattingEnabled"
    case formatting = "rules.formatting"
    case visibility = "rules.visibility"
    case respectGitignore = "rules.respectGitignore"

    var id: String { rawValue }

    var definition: SettingDefinition {
        switch self {
        case .restoreWindows: .init(.general, "启动时恢复窗口", .toggle(true))
        case .appearance:
            .init(.appearance, "外观模式", .picker(defaultID: "system", options: [
                .init("system", "跟随系统"), .init("light", "浅色"), .init("dark", "深色")
            ]))
        case .accent:
            .init(.appearance, "强调色", .picker(defaultID: "system", options: [
                .init("system", "跟随系统"), .init("blue", "蓝色"), .init("purple", "紫色"),
                .init("pink", "粉色"), .init("red", "红色"), .init("orange", "橙色"),
                .init("green", "绿色"), .init("teal", "青色")
            ]))
        case .fileTabStyle:
            .init(.appearance, "标签页栏样式", .picker(defaultID: "integrated", options: [
                .init("integrated", "融合式"), .init("floating", "悬浮式")
            ]))
        case .fontDesign:
            .init(.appearance, "列表字体", .picker(defaultID: "system", options: [
                .init("system", "系统字体"), .init("rounded", "圆体"), .init("serif", "衬线体"),
                .init("monospaced", "等宽字体")
            ]))
        case .fontSize:
            .init(.appearance, "列表字号（点）", .integer(defaultValue: FolioVisualStyle.defaultListFontSize, range: 10...24))
        case .rowHeight: .init(.appearance, "列表行高（点）", .integer(defaultValue: 20, range: 20...96))
        case .rowSpacing: .init(.appearance, "列表图文间距（点）", .integer(defaultValue: 4, range: 0...32))
        case .sidebarRowHeight: .init(.appearance, "侧边栏行高（点）", .integer(defaultValue: 26, range: 20...96))
        case .sidebarRowSpacing: .init(.appearance, "侧边栏图文间距（点）", .integer(defaultValue: 8, range: 0...32))
        case .alternatingRows: .init(.appearance, "交替行背景", .toggle(true))
        case .gridLines: .init(.appearance, "列表网格线", .toggle(false))
        case .reduceMotion: .init(.appearance, "减少动态效果", .toggle(false))
        case .sidebarFavorites: .init(.layout, "显示收藏夹", .toggle(true))
        case .sidebarPins: .init(.layout, "显示已置顶", .toggle(true))
        case .sidebarRecentFiles: .init(.layout, "显示最近使用", .toggle(true))
        case .sidebarCollections: .init(.layout, "显示集合", .toggle(true))
        case .sidebarLocations: .init(.layout, "显示位置", .toggle(true))
        case .locationItems: .init(.layout, "位置项目", .locationItems)
        case .sidebarTree: .init(.layout, "显示目录树", .toggle(true))
        case .statusBarTagRules: .init(.layout, "显示规则打标", .toggle(true))
        case .toolbarLabels: .init(.toolbar, "显示按钮名称", .toggle(false))
        case .contextMenus: .init(.menus, "右键菜单", .contextMenus)
        case .menuShortcuts: .init(.menus, "显示快捷键", .toggle(true))
        case .shortcuts: .init(.input, "快捷键绑定", .shortcuts)
        case .systemCommandCenter: .init(.input, "全局快捷键 ⌃⌥⌘K 打开命令中心", .toggle(false))
        case .systemWindowVisibility: .init(.input, "全局快捷键 ⌥F1 显示或隐藏 Folio", .toggle(true))
        case .chordTimeout: .init(.input, "连续按键超时（毫秒）", .integer(defaultValue: 1000, range: 100...5000))
        case .pointerGestures: .init(.input, "启用鼠标轨迹手势（⌥ 右键拖动）", .toggle(false))
        case .pointerMappings: .init(.input, "鼠标与触控板", .pointerMappings)
        case .hoverPreview: .init(.views, "在文件列表中悬停预览", .toggle(false))
        case .showHidden: .init(.views, "默认显示隐藏文件", .toggle(false))
        case .formattingEnabled: .init(.rules, "启用列表条件格式", .toggle(false))
        case .formatting: .init(.rules, "条件格式规则", .formatting)
        case .visibility: .init(.rules, "分层隐藏规则", .visibility)
        case .respectGitignore: .init(.rules, "按 .gitignore 隐藏文件", .toggle(false))
        }
    }
}
