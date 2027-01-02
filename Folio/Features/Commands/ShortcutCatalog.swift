import SwiftUI

/// Window commands never retain a window or a selected item. An optional target
/// is an identity from the owning feature, resolved again at invocation time.
enum WindowAction: Hashable {
    case newWindow, closeWindow, newTab, closeTab, reopenClosedTab, previousTab, nextTab, pinTab, group, leaveGroup, createGroup
    case toggleFavorite
    case previousSpace, nextSpace, pinSpace
    case sidebar, inspector, path, preview, toolbar, saveLayout
    case splitRight, splitDown, closePane, maximize, swap, swapPositions, lock, unlock, leaveLink, link
    case previewPane, inspectorPane, jobPane, terminal, newTerminal, dock, space, newSpace, editSpace
    case collection, tag, favorite, search, namedView, layout, copyPreset
    case view(FileViewKind), mode(BrowserSelectionMode), copyAs(CopyAsFormat), copyList(CopyListFormat)
    case layoutStyle(LayoutPreset.BuiltIn), iconSize(GridIconSize)
    case clipboardCopy, paste, pasteAndVerify, moveHere, moveHereAndVerify
    case newLink, spaceGroup, leaveSpaceGroup, createSpaceGroup, toggleTag, clearTag, descendants
    case addRemoteStorage, networkConnections, settings, inbox, jobs, recent, trash, chooseApplication, copyFolder, flat, zoomIn, zoomOut, resetZoom
    case chooseShelf, copyShelf, moveShelf
    case openArchive, zip, sevenZip, compress, compressShelf, closeArchive, archiveParent, extract, extractAll
    case renameMember, removeMembers, previewMember, addMembers
    case editCopy, setModeDefault, peek, promoteTab, promotePane, closePeek

    var title: String {
        switch self {
        case .newWindow: "新建主窗口"
        case .closeWindow: "关闭当前窗口"
        case .newTab: "新建标签页"
        case .closeTab: "关闭当前标签页"
        case .reopenClosedTab: "恢复关闭的标签页"
        case .previousTab: "上一个标签页"
        case .nextTab: "下一个标签页"
        case .pinTab: "固定或取消固定标签页"
        case .group: "移到标签页组"
        case .leaveGroup: "移出标签页组"
        case .createGroup: "新建标签页组"
        case .sidebar: "显示或隐藏侧边栏"
        case .inspector: "显示或隐藏检查器"
        case .path: "前往文件夹或编辑路径"
        case .preview: "快速查看"
        case .toggleFavorite: "收藏或取消收藏"
        case .toolbar: "自定义工具栏"
        case .saveLayout: "保存当前布局"
        case .splitRight: "向右拆分面板"
        case .splitDown: "向下拆分面板"
        case .closePane: "关闭当前面板"
        case .maximize: "最大化或还原当前面板"
        case .swap: "交换源和目标"
        case .swapPositions: "与目标面板交换位置"
        case .lock: "锁定目标"
        case .unlock: "解除目标锁定"
        case .leaveLink: "退出联动组"
        case .link: "加入联动组"
        case .previewPane: "新建预览面板"
        case .inspectorPane: "新建检查器面板"
        case .jobPane: "新建任务面板"
        case .terminal: "显示或隐藏终端"
        case .newTerminal: "新建终端会话"
        case .dock: "停靠所有浮动面板"
        case .space: "切换工作空间"
        case .previousSpace: "上一个工作空间"
        case .nextSpace: "下一个工作空间"
        case .pinSpace: "固定或取消固定工作空间"
        case .newSpace: "新建工作空间"
        case .editSpace: "编辑当前工作空间"
        case .collection: "浏览集合"
        case .tag: "浏览文件标签"
        case .favorite: "打开收藏"
        case .search: "打开已存搜索"
        case .namedView: "应用命名视图"
        case .layout: "应用已存布局"
        case .copyPreset: "应用复制预设"
        case .view(let kind): "切换视图 · " + kind.displayTitle
        case .mode(let mode): mode.title
        case .copyAs(let format): "复制为 · " + format.rawValue
        case .copyList(let format): "复制文件名列表 · " + format.title
        case .layoutStyle(let style): "布局 · " + style.rawValue
        case .iconSize(let size): size.title
        case .clipboardCopy: "复制所选项目"
        case .paste: "粘贴项目"
        case .pasteAndVerify: "粘贴项目并校验"
        case .moveHere: "将项目移到这里"
        case .moveHereAndVerify: "将项目移到这里并校验"
        case .newLink: "新建联动组"
        case .spaceGroup: "移到工作空间组"
        case .leaveSpaceGroup: "移出工作空间组"
        case .createSpaceGroup: "新建工作空间组"
        case .toggleTag: "添加或移除文件标签"
        case .clearTag: "清除标签筛选"
        case .descendants: "切换包含子标签"
        case .addRemoteStorage: "添加远程存储…"
        case .networkConnections: "网络连接…"
        case .settings: "打开设置"
        case .inbox: "打开收件箱"
        case .jobs: "查看任务队列"
        case .recent: "最近位置"
        case .trash: "浏览废纸篓"
        case .chooseApplication: "打开方式 · 选择应用"
        case .copyFolder: "复制当前文件夹路径"
        case .flat: "开启或关闭平铺浏览"
        case .zoomIn: "放大列表"
        case .zoomOut: "缩小列表"
        case .resetZoom: "重置列表缩放"
        case .chooseShelf: "切换暂存区"
        case .copyShelf: "复制暂存区到…"
        case .moveShelf: "移动暂存区到…"
        case .openArchive: "作为压缩包打开"
        case .zip: "快速压缩为 ZIP"
        case .sevenZip: "快速压缩为 7z"
        case .compress: "自定义压缩"
        case .compressShelf: "压缩暂存区"
        case .closeArchive: "关闭压缩包"
        case .archiveParent: "压缩包上一级"
        case .extract: "提取所选成员"
        case .extractAll: "解压全部"
        case .renameMember: "重命名压缩包成员"
        case .removeMembers: "从压缩包移除"
        case .previewMember: "预览压缩包成员"
        case .addMembers: "添加文件到压缩包"
        case .editCopy: "管理复制格式预设"
        case .setModeDefault: "选择模式跟随工作空间"
        case .peek: "临时浏览"
        case .promoteTab: "将临时浏览转为标签页"
        case .promotePane: "将临时浏览转为分栏"
        case .closePeek: "退出临时浏览"
        }
    }

    var acceptsTarget: Bool {
        switch self {
        case .spaceGroup, .toggleTag, .chooseShelf, .space, .tag, .collection, .favorite, .search, .namedView, .group, .layout, .link, .copyPreset: true
        default: false
        }
    }

    var symbol: String {
        switch self {
        case .closeTab, .closeWindow, .closePane: "xmark"
        case .toggleFavorite: "star"
        case .pinTab, .pinSpace: "pin"
        case .newTab: "plus.square"
        case .reopenClosedTab: "arrow.uturn.backward.square"
        case .inspector: "sidebar.right"
        case .sidebar: "sidebar.left"
        case .view: "rectangle.grid.2x2"
        case .terminal, .newTerminal: "terminal"
        case .copyAs, .copyList: "doc.on.doc"
        case .addRemoteStorage, .networkConnections: "network"
        case .preview: "eye"
        default: "command"
        }
    }
}

enum ShortcutCatalog {
    struct Entry {
        let id: String
        let command: BrowserCommand
        let category: String
    }

    static let entries: [Entry] = {
        var result: [Entry] = []
        func add(_ id: String, _ command: BrowserCommand, _ category: String) {
            result.append(Entry(id: id, command: command, category: category))
        }
        func append(_ category: String, _ actions: [WindowAction]) {
            for action in actions { add("window." + String(describing: action), .window(action), category) }
        }
        append("窗口与标签页", [.newWindow, .closeWindow, .newTab, .closeTab, .reopenClosedTab,
                         .previousTab, .nextTab, .pinTab, .createGroup, .group, .leaveGroup])
        append("工作空间", [.space, .newSpace, .editSpace, .previousSpace, .nextSpace, .pinSpace,
                         .spaceGroup, .leaveSpaceGroup, .createSpaceGroup])
        append("位置与导航", [.path, .tag, .collection, .favorite, .search,
                         .peek, .promoteTab, .promotePane, .closePeek])
        append("面板与布局", [.sidebar, .inspector, .toolbar, .splitRight, .splitDown, .closePane, .maximize, .swap,
                         .swapPositions, .lock, .unlock, .newLink, .link, .leaveLink, .jobPane, .previewPane, .inspectorPane,
                         .terminal, .newTerminal, .dock, .layout, .saveLayout])
        append("视图", [.preview, .namedView, .flat, .zoomIn, .zoomOut, .resetZoom])
        append("位置与导航", [.recent, .trash, .addRemoteStorage, .networkConnections])
        add("window.refresh", .refresh, "位置与导航")
        add("openDirectoryTab", .openDirectory(.tab), "文件操作")
        add("openDirectoryPane", .openDirectory(.pane), "文件操作")
        add("permanentDelete", .permanentDelete, "文件操作")
        append("文件操作", [.toggleFavorite])
        append("文件操作", [.chooseApplication, .copyFolder, .clipboardCopy, .paste, .pasteAndVerify, .moveHere, .moveHereAndVerify])
        append("暂存与任务", [.chooseShelf, .copyShelf, .moveShelf, .inbox, .jobs])
        append("窗口与标签页", [.settings])
        append("文件标签", [.toggleTag, .clearTag, .descendants])
        append("压缩包", [.openArchive, .zip, .sevenZip, .compress, .compressShelf, .closeArchive, .archiveParent, .extract,
                       .extractAll, .renameMember, .removeMembers, .previewMember, .addMembers])
        append("复制格式", [.copyPreset, .editCopy])
        append("选择", [.setModeDefault])
        for a in ToolbarAction.allCases {
            guard let command = a.command else { continue }
            let group: String = switch a {
            case .selectAll, .clearSelection, .invert: "选择"
            case .split, .switchPane, .shelfPanel, .shelf: "面板与布局"
            case .parent, .back, .forward, .commandCenter, .fullSearch: "位置与导航"
            case .reverseSort, .sortGroup, .resetSort, .hiddenItems, .quickFind: "排序与筛选"
            default: "文件操作"
            }
            add(a.rawValue, command, group)
        }
        for tool in SelectionTool.allCases where tool != .all && tool != .invert {
            add("select." + tool.rawValue, .selection(tool), "选择")
        }
        for mode in BrowserSelectionMode.allCases { add("mode." + mode.rawValue, .window(.mode(mode)), "选择") }
        for kind in FileViewKind.allCases { add("view." + kind.rawValue, .window(.view(kind)), "视图") }
        for size in GridIconSize.allCases { add("icon.\(size.rawValue)", .window(.iconSize(size)), "视图") }
        for format in CopyAsFormat.allCases { add("copyAs.\(format)", .window(.copyAs(format)), "复制格式") }
        for format in CopyListFormat.allCases { add("list." + format.rawValue, .window(.copyList(format)), "复制格式") }
        for style in LayoutPreset.BuiltIn.allCases { add("layout.\(style)", .window(.layoutStyle(style)), "面板与布局") }
        for key in SortCommandPreset.allCases { add("sort." + key.rawValue, .sortBy(key), "排序与筛选") }
        for key in GroupCommandPreset.allCases { add("group." + key.rawValue, .groupBy(key), "排序与筛选") }
        let options: [BrowserCommand] = [.clearGrouping, .collapseAllGroups, .expandAllGroups,
            .cycleDirectoryPlacement, .toggleSortNullPlacement, .cycleFilterSyntax,
            .toggleFilterCaseSensitive, .toggleFilterMultipleTerms, .toggleFilterFolders]
        for option in options { add("options.\(option)", option, "排序与筛选") }
        return result
    }()

    static let commands = entries.map(\.command)
    static let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.command) })
    static let byCommand = Dictionary(uniqueKeysWithValues: entries.map { ($0.command, $0) })
}

extension BrowserCommand {
    var requiresManualTags: Bool {
        switch self {
        case .window(.tag, _), .window(.toggleTag, _), .window(.clearTag, _), .window(.descendants, _),
             .navigateTag, .groupBy(.tagFirst), .groupBy(.tagCombined): true
        default: false
        }
    }

    var baseCommand: Self {
        if case let .window(action, _) = self { return .window(action) }
        return self
    }

    var targetID: String? {
        if case let .window(_, id) = self { return id }
        return nil
    }

    func targeting(_ id: String?) -> Self? {
        guard let id else { return baseCommand }
        guard case let .window(action, _) = self, action.acceptsTarget,
              !id.isEmpty, id.utf8.count <= 512, !id.contains(where: \.isNewline) else { return nil }
        switch action {
        case .tag, .toggleTag:
            guard id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).count == 2,
                  id.first != ":", id.last != ":" else { return nil }
        case .collection:
            let parts = id.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count >= 4, UUID(uuidString: String(parts[parts.count - 2])) != nil,
                  !parts.contains(where: \.isEmpty) else { return nil }
        default:
            guard UUID(uuidString: id)?.uuidString == id else { return nil }
        }
        return .window(action, id)
    }
}
