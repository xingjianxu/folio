import SwiftUI

struct SidebarTagTree: View {
    let browser: BrowserState
    let tags: TagSession

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.folioTheme) private var theme
    @State private var isSectionCollapsed = false
    @State private var creatingTag = false
    @State private var newTagParent: TagID?
    @State private var newTagName = ""
    @State private var newTagColor: TagColor = .blue
    @State private var newTagAliases = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SidebarDisclosure(title: "标签", isCollapsed: isSectionCollapsed) {
                    isSectionCollapsed.toggle()
                }
                .accessibilityIdentifier("sidebar.section.tags")

                Button {
                    newTagParent = nil
                    newTagName = ""
                    newTagAliases = ""
                    newTagColor = .blue
                    creatingTag = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("新建标签")
                .accessibilityLabel("新建标签")
                .accessibilityIdentifier("sidebar.tag.add")
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
            .padding(.bottom, 3)

            if !isSectionCollapsed {
                let rows = tags.treeRows()
                if rows.isEmpty {
                    Text("暂无标签")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, FolioVisualStyle.Spacing.small)
                } else {
                    ForEach(rows) { row in
                        tagRow(row)
                    }
                }
            }
        }
        .sheet(isPresented: $creatingTag) {
            createTagSheet
        }
    }

    private func tagRow(_ row: TagTreeRow) -> some View {
        let isSelected = tags.activeFilter?.tagID == row.tag.id
        let displayCount = row.hasChildren && row.subtreeUsageCount > row.tag.usageCount
            ? "\(row.tag.usageCount)/\(row.subtreeUsageCount)"
            : "\(row.tag.usageCount)"

        return HStack(spacing: 4) {
            if row.hasChildren {
                Button {
                    tags.toggleExpanded(row.tag.id)
                } label: {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isExpanded ? "折叠 \(row.tag.name)" : "展开 \(row.tag.name)")
                .accessibilityIdentifier("sidebar.tag.disclosure.\(row.tag.id)")
            } else {
                Spacer().frame(width: 12)
            }

            Button {
                if isSelected {
                    tags.clearFilter()
                } else {
                    tags.navigate(to: row.tag.id, includeDescendants: true)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: row.tag.symbolName)
                        .font(.caption)
                        .foregroundStyle(row.tag.tint)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    Text(row.tag.name)
                        .font(theme.font)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    let target = tags.instanceID + ":" + row.tag.id.rawValue
                    if let binding = SettingsStore.shared.active.shortcuts.first(where: {
                        $0.command == .window(.tag, target) && $0.scope == .browser
                    }) {
                        Text(binding.keyTitle)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(displayCount)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .accessibilityIdentifier("sidebar.tag.count.\(row.tag.id)")
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.caption2.bold())
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: theme.sidebarRows.rowHeight)
                .padding(.trailing, FolioVisualStyle.Spacing.small)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("标签 \(row.tag.name)")
            .accessibilityValue(
                "\(isSelected ? "已筛选，" : "")使用 \(row.tag.usageCount) 次"
            )
            .accessibilityIdentifier("sidebar.tag.\(row.tag.id)")
        }
        .padding(.leading, CGFloat(min(row.depth, 5)) * 10)
        .modifier(FolioSelectionStyle(
            isSelected: isSelected,
            isFocused: false,
            boundaries: .init(contrast: contrast, reduceTransparency: reduceTransparency)
        ))
        .modifier(SidebarTagDropModifier(tagID: row.tag.id, tags: tags))
        .contextMenu {
            contextMenu(for: row)
        }
    }

    @ViewBuilder
    private func contextMenu(for row: TagTreeRow) -> some View {
        let current = MenuShortcuts.current
        let shortcuts = current?.context.browser === browser && current?.context.tags === tags ? current : nil
        let target = tags.instanceID + ":" + row.tag.id.rawValue
        let sameFilter = tags.activeFilter?.tagID == row.tag.id && tags.errorMessage == nil
        let includesChildren = tags.activeFilter?.includeDescendants == true
        let exact = sameFilter && includesChildren ? shortcuts?.hint(for: .window(.descendants)) : nil
        ContextMenuButton(title: "筛选此标签", shortcut: exact) {
            tags.navigate(to: row.tag.id, includeDescendants: false)
        }
        if row.hasChildren {
            let navigate = BrowserCommand.window(.tag, target)
            let commands = sameFilter && !includesChildren ? [navigate, .window(.descendants)] : [navigate]
            ContextMenuButton(title: "包含子标签筛选", shortcut: shortcuts?.hint(forAny: commands)) {
                tags.navigate(to: row.tag.id, includeDescendants: true)
            }
        }
        let selectedRefs = browser.selectedItems.map { TagSession.itemRef(for: $0, instanceID: tags.instanceID) }
        if !selectedRefs.isEmpty {
            Divider()
            let edit = shortcuts?.hint(for: .window(.toggleTag, target))
            let adds = edit != nil && tags.selectionState(for: row.tag.id, in: selectedRefs).nextToggleAdds
            ContextMenuButton(title: "为所选 \(selectedRefs.count) 项添加此标签", shortcut: adds ? edit : nil) {
                do { try tags.assign([row.tag.id], to: selectedRefs) }
                catch { tags.errorMessage = error.localizedDescription }
            }
            ContextMenuButton(title: "从所选 \(selectedRefs.count) 项移除此标签", shortcut: adds ? nil : edit) {
                do { try tags.unassign([row.tag.id], from: selectedRefs) }
                catch { tags.errorMessage = error.localizedDescription }
            }
        }
        Divider()
        Button("新建子标签…") {
            newTagParent = row.tag.id
            newTagName = ""
            newTagAliases = ""
            newTagColor = row.tag.resolvedColor ?? .blue
            creatingTag = true
        }
        Button("删除标签", role: .destructive) {
            do {
                try tags.deleteTag(id: row.tag.id)
            } catch {
                tags.errorMessage = error.localizedDescription
            }
        }
        .disabled(row.hasChildren)
    }

    private var createTagSheet: some View {
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
            Text(newTagParent == nil ? "新建标签" : "新建子标签")
                .font(.headline)
            TextField("标签名称", text: $newTagName)
                .accessibilityIdentifier("createTagName")
            TextField("别名（用逗号分隔）", text: $newTagAliases)
                .accessibilityIdentifier("createTagAliases")
            HStack(spacing: 8) {
                Text("颜色")
                    .foregroundStyle(.secondary)
                ForEach(TagColor.allCases) { option in
                    Button {
                        newTagColor = option
                    } label: {
                        Circle()
                            .fill(option.color)
                            .frame(width: 16, height: 16)
                            .overlay {
                                if newTagColor == option {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("颜色 \(option.label)")
                }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { creatingTag = false }
                    .keyboardShortcut(.cancelAction)
                Button("创建") {
                    let aliases = newTagAliases
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    do {
                        try tags.createTag(CreateTagInput(
                            name: newTagName,
                            parentID: newTagParent,
                            color: newTagColor.rawValue,
                            aliases: aliases
                        ))
                        creatingTag = false
                    } catch {
                        tags.errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("confirmCreateTag")
            }
        }
        .padding(FolioVisualStyle.Spacing.large)
        .frame(width: 320)
    }
}

private struct SidebarTagDropModifier: ViewModifier {
    let tagID: TagID
    let tags: TagSession
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.accentColor, lineWidth: isTargeted ? 1.5 : 0)
                    .background(Color.accentColor.opacity(isTargeted ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
            )
            .dropDestination(for: TagDragPayload.self) { payloads, _ in
                guard !payloads.isEmpty else { return false }
                var accepted = false
                for payload in payloads {
                    if tags.drop(payload, onto: tagID) {
                        accepted = true
                    }
                }
                return accepted
            } isTargeted: { targeted in
                isTargeted = targeted
            }
    }
}
