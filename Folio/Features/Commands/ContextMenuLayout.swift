import Foundation

enum MenuScope: String, CaseIterable {
    case file, directory, image, archive, multiple, result, background, tab, path

    var title: String {
        switch self {
        case .file: "普通文件"
        case .directory: "文件夹"
        case .image: "图片"
        case .archive: "压缩包"
        case .multiple: "多选"
        case .result: "整个结果集"
        case .background: "空白处"
        case .tab: "标签页"
        case .path: "路径节点"
        }
    }

    var supportsServices: Bool {
        switch self {
        case .file, .directory, .image, .archive, .multiple: true
        default: false
        }
    }

    var actions: [ContextAction] {
        switch self {
        case .file, .directory, .image, .archive, .multiple:
            var actions: [ContextAction] = [.open]
            if self == .directory { actions += [.openDirectoryTab, .openDirectoryPane] }
            actions.append(.openWith)
            if self != .multiple { actions.append(.preview) }
            return actions + [.rename, .copyName, .copyAs, .favorite, .collect, .quickZIP,
                              .compressFiles, .copy, .move, .link, .delete]
        case .result: return [.copy, .move, .favorite]
        case .background:
            return [.newFolder, .newFile, .newClipboardFile, .favorite, .reverseSort, .hiddenItems,
                    .selectAll, .back, .forward, .parent, .refresh, .copyPath]
        case .tab: return [.pin, .favorite, .newGroup, .moveToGroup, .ungroup, .close]
        case .path: return [.copyName, .copyToHere, .copyPath, .navigate]
        }
    }
}

extension ContextMenuTarget {
    var menuScope: MenuScope {
        if result != nil { return .result }
        guard let first = items.first else { return .background }
        if items.count > 1 { return .multiple }
        switch PreviewFormat(first) {
        case .directory: return .directory
        case .image: return .image
        case .archive: return .archive
        default: return .file
        }
    }
}

enum ContextAction: String, CaseIterable {
    case open, openDirectoryTab, openDirectoryPane, openWith, preview
    case rename, copyName, copyAs, favorite, collect, quickZIP, compressFiles, copy, move, link, delete
    case newFolder, newFile, newClipboardFile, reverseSort, hiddenItems, selectAll, back, forward, parent, refresh, copyPath
    case pin, newGroup, moveToGroup, ungroup, close, copyToHere, navigate

    var command: BrowserCommand? {
        switch self {
        case .openDirectoryTab: .openDirectory(.tab)
        case .openDirectoryPane: .openDirectory(.pane)
        case .refresh: .refresh
        default: ToolbarAction(rawValue: rawValue)?.command
        }
    }

    var title: String {
        switch self {
        case .openWith: "打开方式"
        case .preview: "快速查看"
        case .quickZIP: "压缩"
        case .compressFiles: "压缩选项"
        case .copyName: "复制名称"
        case .copyAs: "复制为"
        case .copyPath: "复制完整路径"
        case .hiddenItems: "显示隐藏项目"
        case .refresh: "刷新"
        case .favorite: "收藏"
        case .pin: "固定或取消固定标签页"
        case .newGroup: "新建标签页组…"
        case .moveToGroup: "移到标签页组"
        case .ungroup: "移出标签页组"
        case .close: "关闭标签页"
        case .copyToHere: "复制到此处的路径"
        case .navigate: "前往此文件夹"
        default: command?.result(in: nil).title ?? rawValue
        }
    }

    var startsSection: Bool {
        switch self {
        case .rename, .delete, .reverseSort, .back, .newGroup, .close, .navigate: true
        default: false
        }
    }
}

struct ContextMenuLayout: Equatable {
    enum Group: String, CaseIterable {
        case main, organize, navigation, more

        var title: String {
            switch self {
            case .main: "主菜单"
            case .organize: "整理"
            case .navigation: "导航"
            case .more: "更多操作"
            }
        }
    }

    enum Display: String, CaseIterable {
        case always, available, hidden

        var title: String {
            switch self {
            case .always: "显示"
            case .available: "仅可用时显示"
            case .hidden: "隐藏"
            }
        }
    }

    struct Row: Equatable, Identifiable {
        let action: ContextAction
        var group: Group = .main
        var display: Display = .always
        var id: ContextAction { action }
    }

    var rows: [Row]
    var services: Bool

    init(_ scope: MenuScope) {
        rows = scope.actions.map { Row(action: $0) }
        services = scope.supportsServices
    }

    func isValid(for scope: MenuScope) -> Bool {
        let expected = scope.actions
        return (!services || scope.supportsServices) && rows.count == expected.count
            && Set(rows.map(\.action)) == Set(expected)
    }

    struct Block<Item>: Identifiable {
        let id: ContextAction
        let group: Group
        var items: [Item]
        let divider: Bool
    }

    /// Keep dynamic items (e.g. Option alternates) together. A submenu takes
    /// the position of its first visible child and disappears if empty.
    func blocks<Item>(enabled: (Item) -> Bool, items: (ContextAction) -> [Item]) -> [Block<Item>] {
        var output = [Block<Item>]()
        for row in rows where row.display != .hidden {
            var children = items(row.action)
            if row.display == .available {
                if row.action == .copyName {
                    // The alternate belongs to the primary action even if disabled.
                    guard let first = children.first, enabled(first) else { continue }
                } else {
                    children = children.filter(enabled)
                }
            }
            guard !children.isEmpty else { continue }
            if row.group != .main, let index = output.firstIndex(where: { $0.group == row.group }) {
                output[index].items += children
            } else {
                output.append(.init(id: row.action, group: row.group, items: children,
                                    divider: !output.isEmpty && row.action.startsSection))
            }
        }
        return output
    }
}
