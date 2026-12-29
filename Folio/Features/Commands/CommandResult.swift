import Foundation

struct CommandResult: Identifiable {
    let id: BrowserCommand
    let title: String
    let symbol: String
    var directory: FolioResource?

    @MainActor
    static func search(_ query: String, in context: CommandContext) -> [Self] {
        guard context.acceptsCommands else { return [] }
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let spaces = context.spaces?.matches(input) {
            return spaces.map { Self(id: .activateSpace($0.id), title: $0.name, symbol: $0.icon) }
        }
        if let tagMatches = context.tags?.matchesNavigation(input) {
            return tagMatches.map { match in
                let title = match.path == match.tag.name ? "#\(match.tag.name)" : "#\(match.path)"
                return Self(id: .navigateTag(match.tag.id), title: title, symbol: match.tag.symbolName)
            }
        }
        if let collections = context.collections, let matches = collections.matches(input) {
            return matches.map { Self(id: .navigateCollection($0.id), title: collections.title(for: $0), symbol: "square.stack") }
        }
        let commandsOnly = input.hasPrefix(">")
        let term = commandsOnly ? input.dropFirst().trimmingCharacters(in: .whitespaces) : input
        var results: [Self] = []
        if !commandsOnly && !term.isEmpty && context.hasDirectory {
            for item in context.browser.visibleItems where item.name.localizedStandardContains(term) {
                results.append(Self(id: .select(item.id), title: item.name, symbol: item.kind.systemImage,
                                    directory: item.kind == .directory ? item.resource : nil))
            }
        }
        let first: [BrowserCommand] = [
            .back, .forward, .reverseSort, .name(.newFolder), .name(.newFile), .name(.rename),
            .delete, .open, .parent, .selectAll, .clearSelection, .transfer(.copy), .transfer(.move),
            .transfer(.createSymlink), .collect, .shelfPopover, .shelfPanel, .toggleSplit, .switchPane, .history, .undoOperation
        ]
        let actions = first + ShortcutCatalog.commands.filter { $0 != .commandCenter && !first.contains($0) }
        for action in actions where action.isAvailable(in: context) {
            let result = action.result(in: context.layout)
            if term.isEmpty || result.title.localizedStandardContains(term) {
                results.append(result)
            }
        }
        if !commandsOnly, !term.isEmpty {
            let fullSearch = BrowserCommand.fullSearch(term)
            if fullSearch.isAvailable(in: context) { results.append(fullSearch.result(in: context.layout)) }
        }
        return results
    }

    @MainActor
    static func search(_ query: String, in browser: BrowserState) -> [Self] {
        search(query, in: CommandContext(browser: browser))
    }

    @MainActor
    func perform(in browser: BrowserState) {
        id.perform(in: CommandContext(browser: browser))
    }
}

extension BrowserCommand {
    func result(in layout: PaneLayout?) -> CommandResult {
        let split = layout?.isSplit == true
        let label: (String, String) = switch self {
        case let .window(action, _): (action.title, action.symbol)
        case .toggleItemPin: ("置顶或取消置顶所选项目", "pin")
        case .collect: ("加入暂存区", "tray.and.arrow.down")
        case .shelfPopover: ("显示暂存区", "tray")
        case .shelfPanel: ("新建暂存面板", "rectangle.split.2x1")
        case .back: ("后退", "chevron.backward")
        case .forward: ("前进", "chevron.forward")
        case .parent: ("上级文件夹", "arrow.up")
        case .reverseSort: ("反转名称排序", "arrow.up.arrow.down")
        case let .name(command): (command.title, command.symbol)
        case .delete: ("删除", "trash")
        case .open: ("打开", "folder")
        case .openDirectory(.tab): ("在新 Tab 中打开", "plus.square.on.square")
        case .openDirectory(.pane): ("在新面板中打开", "rectangle.split.2x1")
        case let .transfer(kind): (kind.actionTitle(in: layout), kind.symbol)
        case .clearSelection: ("清除选择", "circle")
        case .toggleSplit: (split ? "保留当前栏" : "左右分栏", split ? "rectangle" : "rectangle.split.2x1")
        case .activateSpace: ("切换工作空间", "square.stack.3d.up")
        case .navigateTag: ("浏览标签", "tag")
        case .navigateCollection: ("浏览集合", "square.stack")
        case .switchPane: ("切换浏览面板", "arrow.left.arrow.right")
        case .history: ("操作历史", "clock.arrow.circlepath")
        case .undoOperation: ("撤销最近的文件操作", "arrow.uturn.backward")
        case .commandCenter: ("搜索文件或命令", "magnifyingglass")
        case let .fullSearch(term): (term.isEmpty ? "完整搜索" : "完整搜索「\(term)」", "magnifyingglass")
        case .select: ("选择项目", "document")
        case let .selection(tool): tool.label
        case .showSortGroupPanel: ("列排序与分组面板", "arrow.up.arrow.down.square")
        case let .sortBy(preset): preset.label
        case let .groupBy(preset): preset.label
        case .clearGrouping: ("取消分组", "rectangle.stack")
        case .collapseAllGroups: ("折叠全部分组", "rectangle.compress.vertical")
        case .expandAllGroups: ("展开全部分组", "rectangle.expand.vertical")
        case .cycleDirectoryPlacement: ("切换文件夹位置（置顶/置底/混合）", "folder")
        case .toggleSortNullPlacement: ("切换空值位置（置顶/置底）", "questionmark.circle")
        case .resetSortSpec: ("恢复默认排序", "arrow.uturn.backward")
        case .toggleHiddenItems: ("切换显示隐藏项目", "eye")
        case .toggleQuickFind: ("切换快速定位 / 即时过滤", "scope")
        case .cycleFilterSyntax: ("切换过滤语法（模糊/通配符/正则）", "line.3.horizontal.decrease.circle")
        case .toggleFilterCaseSensitive: ("切换过滤区分大小写", "textformat.size")
        case .toggleFilterMultipleTerms: ("切换过滤多关键词", "text.word.spacing")
        case .toggleFilterFolders: ("切换过滤文件夹", "folder.badge.questionmark")
        }
        return CommandResult(id: self, title: label.0, symbol: label.1)
    }
}
