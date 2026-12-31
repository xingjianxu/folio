import SwiftUI

extension CommandContext {
    /// Keep the original panes and file selection for the lifetime of the panel.
    /// Navigation results carry their own target IDs and survive a directory refresh.
    func commandCenterHandler() -> (BrowserCommand) -> Void {
        let source = browser.currentLocation
        let selection = browser.selectedIDs
        let resultSelection = browser.resultSelection
        let destination = target?.currentLocation
        let sourceID = browser.directory?.resource?.id
        let destinationID = target?.directory?.resource?.id
        return { command in
            guard acceptsCommands else { return }
            switch command {
            case .activateSpace, .navigateTag, .navigateCollection: break
            default:
                guard browser.currentLocation == source, browser.selectedIDs == selection,
                      browser.resultSelection == resultSelection, browser.directory?.resource?.id == sourceID,
                      target?.currentLocation == destination, target?.directory?.resource?.id == destinationID else { return }
            }
            command.perform(in: self)
        }
    }
}

extension CommandResult {
    enum Section: String, CaseIterable {
        case files = "当前列表", tabs = "已打开的标签页", favorites = "收藏夹", recent = "最近访问"
        case commands = "命令", indexed = "已索引位置", search = "完整搜索"
        case spaces = "工作空间", tags = "标签", collections = "集合"

        var action: String {
            switch self {
            case .files: "选中"
            case .commands: "执行"
            case .search: "搜索"
            case .spaces, .tabs: "切换"
            case .tags, .collections, .favorites: "浏览"
            case .indexed: "定位"
            case .recent: "进入"
            }
        }
    }

    var section: Section {
        switch id {
        case .select: .files
        case .activateSpace: .spaces
        case .navigateTag: .tags
        case .navigateCollection: .collections
        case .fullSearch(let term) where !term.isEmpty: .search
        default: .commands
        }
    }
}

/// Size the viewport from the same groups used for drawing. The top edge is
/// anchored using the largest possible mix of groups, even for a single match.
struct CommandCenterLayout {
    static let header: CGFloat = 64
    static let footer: CGFloat = 36
    static let row: CGFloat = 38
    static let heading: CGFloat = 28
    static let separator: CGFloat = 12
    static let inset: CGFloat = 8
    static let radius: CGFloat = 22
    private static let capacity = 8
    private static let chrome = header + footer + 2 + 2 * inset
    static let maximumHeight = chrome + CGFloat(capacity) * row + 6 * heading + separator

    static func height(for results: [CommandResult]) -> CGFloat {
        height(sections: results.prefix(capacity).map(\.section))
    }

    static func height(sections rows: [CommandResult.Section]) -> CGFloat {
        guard !rows.isEmpty else { return chrome + 2 * row }
        let sections = Set(rows.prefix(capacity))
        var height = chrome + CGFloat(min(capacity, rows.count)) * row
        for section in sections {
            if section == .search {
                if sections.count > 1 { height += separator }
            } else { height += heading }
        }
        return height
    }

    static func frame(height: CGFloat, screen: CGRect) -> CGRect {
        let area = screen.insetBy(dx: 16, dy: 16)
        let width = min(660, area.width)
        let top = area.maxY - max(0, (area.height - maximumHeight) / 3).rounded()
        let visibleHeight = min(height, top - area.minY)
        return CGRect(x: (area.midX - width / 2).rounded(), y: top - visibleHeight,
                      width: width, height: visibleHeight)
    }
}

struct CommandCenter: View {
    private typealias Layout = CommandCenterLayout
    let session: CommandSession
    let resize: (CGFloat) -> Void
    private var context: CommandContext { session.context }
    private var query: String { session.text }
    private var panelHeight: CGFloat {
        if session.previewing { return 480 }
        return Layout.height(sections: session.results.prefix(8).map(\.section))
    }

    @Environment(\.folioTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let results = session.results
        let selected = session.selection
        let shape = RoundedRectangle(cornerRadius: Layout.radius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 23))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                CommandQueryField(text: Binding(get: { query }, set: session.update), session: session) { key in
                    switch key {
                    case .escape: session.escape()
                    case .return: session.run(.enter)
                    case .upArrow: session.step(-1)
                    case .downArrow: session.step(1)
                    default: break
                    }
                }
                if session.searching { ProgressView().controlSize(.small) }
                if query.isEmpty {
                    prefixes.frame(maxWidth: 400, alignment: .trailing)
                } else {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { session.update("") }
                        .labelStyle(.iconOnly)
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("clearCommandQuery")
                }
            }
            .padding(.horizontal, 22)
            .frame(height: Layout.header)
            rule
            if let selected {
                list(results, selected: selected)
                    .opacity(session.previewing ? 0 : 1)
                    .accessibilityHidden(session.previewing)
                    .allowsHitTesting(!session.previewing)
                    .overlay { if session.previewing { preview } }
            } else {
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("noCommandResults")
            }
            rule
            footer
        }
        .buttonStyle(.plain)
        .background {
            // Keep secondary text readable when the panel straddles light and dark windows.
            Color(nsColor: .windowBackgroundColor).opacity(opaque ? 1 : scheme == .dark ? 0.58 : 0.22)
        }
        .overlay {
            shape.strokeBorder(contrast == .increased ? Color.primary : .primary.opacity(0.15),
                               lineWidth: contrast == .increased ? 2 : 1)
                .allowsHitTesting(false)
        }
        .onChange(of: panelHeight, initial: true) { _, height in resize(height) }
    }

    private var rule: some View {
        Rectangle().fill(.separator).frame(height: 1).padding(.horizontal, 12).accessibilityHidden(true)
    }

    private var preview: some View {
        VStack(spacing: 6) {
            Text(verbatim: session.selected?.title ?? "")
                .font(.headline).lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("commandPreviewTitle")
            if let url = session.previewURL {
                PaneQuickLook(url: url).allowsHitTesting(false)
            } else if let notice = session.notice {
                Spacer()
                Label(notice, systemImage: "exclamationmark.triangle")
                Spacer()
            } else { Spacer(); ProgressView(); Spacer() }
        }
        .padding(10)
    }

    private var prefixes: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                prefix(">", "命令")
                categories
            }.fixedSize()
            HStack {
                prefix(">", "命令")
                Menu("更多") { categories }.menuStyle(.borderlessButton)
            }.fixedSize()
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var categories: some View {
        prefix("/", "目录")
        if context.browser.isLive { prefix("*", "收藏") }
        prefix("%", "标签页")
        if context.browser.isLive { prefix("~", "最近") }
        if context.tags != nil { prefix("#", "标签") }
        if context.collections != nil { prefix(":", "集合") }
        if context.spaces != nil { prefix("@", "空间") }
    }

    private func prefix(_ symbol: String, _ title: String) -> some View {
        Button { session.update(symbol) } label: {
            Text("\(symbol) \(title)").frame(height: 30).contentShape(Rectangle())
        }
        .accessibilityIdentifier("commandPrefix.\(symbol)")
    }

    private var emptyMessage: String {
        if context.spaces?.matches(query) != nil { return "没有匹配的工作空间" }
        if context.tags?.matchesNavigation(query) != nil { return "没有匹配的标签" }
        if context.collections?.matches(query) != nil { return "没有匹配的集合" }
        if query.trimmingCharacters(in: .whitespaces).hasPrefix(">") { return "没有匹配的命令" }
        if session.searching { return "正在搜索已索引位置…" }
        switch session.query.scope {
        case .folders: return "没有匹配的目录"
        case .favorites: return "没有匹配的收藏"
        case .tabs: return "没有匹配的标签页"
        case .recent: return "没有匹配的访问记录"
        default: return "没有匹配的文件或命令"
        }
    }

    private func list(_ results: [CommandHit], selected: CommandHit.Target) -> some View {
        let groups = Dictionary(grouping: results, by: \.section)
        var seen = Set<CommandResult.Section>()
        let sections = results.compactMap { seen.insert($0.section).inserted ? $0.section : nil }
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections, id: \.self) { section in
                        if let entries = groups[section] {
                            if section == .search {
                                if groups.count > 1 { rule.frame(height: Layout.separator) }
                            } else {
                                Text(query.isEmpty ? "可用命令" : section.rawValue)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 12)
                                    .frame(height: Layout.heading)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            let rows = ForEach(entries) { result in
                                row(result, selected: result.id == selected)
                            }
                            if section == .files || section == .recent || section == .indexed {
                                LazyVStack(spacing: 0) { rows }
                            } else {
                                rows
                            }
                        }
                    }
                }
            }
            .padding(Layout.inset)
            .id(query)
            .onChange(of: selected) {
                if selected == results.first?.id {
                    proxy.scrollTo(results[0].section, anchor: .top)
                } else { proxy.scrollTo(selected) }
            }
        }
    }

    private func title(_ result: CommandHit, selected: Bool) -> Text {
        var value = AttributedString(result.title)
        for range in result.match.highlights {
            guard let highlight = Range(range, in: value) else { continue }
            value[highlight].inlinePresentationIntent = .stronglyEmphasized
            value[highlight].foregroundColor = selected ? Color.white : (theme.accent ?? .accentColor)
        }
        return Text(value)
    }

    private func row(_ result: CommandHit, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button { session.run(.enter, clicked: result) } label: {
            HStack(spacing: 13) {
                Group {
                    if let item = result.item {
                        Image(item: item).fileIconSize(20)
                    } else {
                        Image(systemName: result.symbol).font(.system(size: 16))
                    }
                }
                .frame(width: 20)
                .accessibilityHidden(true)
                title(result, selected: selected).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                if !result.detail.isEmpty {
                    Text(verbatim: result.detail).font(.system(size: 12)).opacity(0.8)
                        .lineLimit(1).truncationMode(.middle).help(result.path)
                }
                Spacer(minLength: 4)
                if selected {
                    HStack(spacing: 5) {
                        Text(result.action)
                        Image(systemName: "return")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityHidden(true)
                }
            }
            .font(.system(size: 15))
            .padding(.horizontal, 13)
            .frame(height: Layout.row)
            .contentShape(Rectangle())
            .foregroundStyle(selected ? Color.white : .primary)
            .background(selected ? theme.accent ?? .accentColor : .clear, in: shape)
            .overlay {
                if selected && theme.marksSelection { shape.strokeBorder(.primary, lineWidth: 2) }
            }
        }
        .accessibilityLabel(Text(verbatim: result.title))
        .accessibilityValue(result.detail)
        .accessibilityHint(result.action)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var hints: some View {
        if session.previewing {
            Text("↑↓ 切换文件    空格 / esc 返回")
        } else if let selected = session.selected, let saved = selected.reference {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    if selected.canPreview { Text(session.choosing ? "空格 预览" : "↑↓ 选择后空格预览") }
                    Text("⌘↵ 新标签页")
                    Text("⌥↵ 另一栏")
                    Text("⌘C 复制")
                    if String(data: saved.location.address.local.path, encoding: .utf8) != nil {
                        Text("⌥⌘C 路径")
                    }
                }.fixedSize()
                Text("↑↓ 选择    ⌘↵ 新标签页    ⌥↵ 另一栏")
            }
        } else { Text("↑↓ 选择    esc 关闭").fixedSize() }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if session.confirmingClear {
                Text("清空当前工作空间的目录访问记录？")
                Spacer()
                Button("取消") { session.confirmingClear = false }
                Button("确认清空") { session.clearHistory() }.foregroundStyle(.red)
            } else if let message = session.notice {
                Text(verbatim: message).lineLimit(1).help(message).accessibilityIdentifier("commandNotice")
                Spacer()
            } else {
                if session.query.scope == .recent && session.hasHistory && !session.previewing {
                    Button("清空访问记录…") { session.confirmingClear = true }.fixedSize()
                } else if let path = context.layout?.direction.sourcePath {
                    Image(systemName: "folder").accessibilityHidden(true)
                    Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).help(path)
                }
                Spacer(minLength: 4)
                hints.layoutPriority(1)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .frame(height: Layout.footer)
    }
}
