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
        case files = "当前列表", commands = "命令", search = "完整搜索"
        case spaces = "工作空间", tags = "标签", collections = "集合"

        var action: String {
            switch self {
            case .files: "选中"
            case .commands: "执行"
            case .search: "搜索"
            case .spaces: "切换"
            case .tags, .collections: "浏览"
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
    static let maximumHeight = chrome + CGFloat(capacity) * row + 2 * heading + separator

    static func height(for results: [CommandResult]) -> CGFloat {
        guard !results.isEmpty else { return chrome + 2 * row }
        let rows = results.prefix(capacity)
        let sections = Set(rows.map(\.section))
        var height = chrome + CGFloat(rows.count) * row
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
    let context: CommandContext
    let resize: (CGFloat) -> Void
    let finish: (BrowserCommand?) -> Void

    @Environment(\.folioTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var query = ""
    @State private var selection: BrowserCommand?

    var body: some View {
        let results = CommandResult.search(query, in: context)
        let index = selection.flatMap { id in results.firstIndex { $0.id == id } } ?? 0
        let selected = results.isEmpty ? nil : results[index].id
        let shape = RoundedRectangle(cornerRadius: Layout.radius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 23))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                CommandQueryField(text: Binding(get: { query }, set: updateQuery)) { key in
                    switch key {
                    case .escape: finish(nil)
                    case .return: if let selected { finish(selected) }
                    case .upArrow: if index > 0 { selection = results[index - 1].id }
                    case .downArrow: if index + 1 < results.count { selection = results[index + 1].id }
                    default: break
                    }
                }
                if query.isEmpty {
                    prefixes
                } else {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { updateQuery("") }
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
        .onChange(of: Layout.height(for: results), initial: true) { _, height in resize(height) }
    }

    private var rule: some View {
        Rectangle().fill(.separator).frame(height: 1).padding(.horizontal, 12).accessibilityHidden(true)
    }

    private func updateQuery(_ value: String) {
        selection = nil
        query = value
    }

    private var prefixes: some View {
        HStack(spacing: 14) {
            prefix(">", "命令")
            if context.tags != nil { prefix("#", "标签") }
            if context.collections != nil { prefix(":", "集合") }
            if context.spaces != nil { prefix("@", "空间") }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
        .fixedSize()
    }

    private func prefix(_ symbol: String, _ title: String) -> some View {
        Button { updateQuery(symbol) } label: {
            Text("\(symbol) \(title)").frame(height: 30).contentShape(Rectangle())
        }
        .accessibilityIdentifier("commandPrefix.\(symbol)")
    }

    private var emptyMessage: String {
        if context.spaces?.matches(query) != nil { return "没有匹配的工作空间" }
        if context.tags?.matchesNavigation(query) != nil { return "没有匹配的标签" }
        if context.collections?.matches(query) != nil { return "没有匹配的集合" }
        if query.trimmingCharacters(in: .whitespaces).hasPrefix(">") { return "没有匹配的命令" }
        return "没有匹配的文件或命令"
    }

    private func list(_ results: [CommandResult], selected: BrowserCommand) -> some View {
        let groups = Dictionary(grouping: results, by: \.section)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(CommandResult.Section.allCases, id: \.self) { section in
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
                            if section == .files {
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

    private func row(_ result: CommandResult, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button { finish(result.id) } label: {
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
                Text(verbatim: result.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if selected {
                    HStack(spacing: 5) {
                        Text(result.section.action)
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
        .accessibilityHint(result.section.action)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let path = context.layout?.direction.sourcePath {
                Image(systemName: "folder").accessibilityHidden(true)
                let label = context.browser.currentLocation?.nativeDirectoryPath == path
                    ? (path as NSString).abbreviatingWithTildeInPath : path
                Text(verbatim: label).lineLimit(1).truncationMode(.middle).help(path)
            }
            Spacer(minLength: 4)
            Text("↑↓ 选择").fixedSize()
            Text("esc 关闭").fixedSize().padding(.leading, 8)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .frame(height: Layout.footer)
    }
}
