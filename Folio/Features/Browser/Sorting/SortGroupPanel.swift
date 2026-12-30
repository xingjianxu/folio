import SwiftUI
import UniformTypeIdentifiers

// MARK: - Active Group Summary Bar

struct ActiveGroupBar: View {
    let browser: BrowserState
    let snapshot: GroupedSnapshot

    var body: some View {
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            Label(groupSummary, systemImage: "rectangle.3.group")
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("activeGroupSummary")

            Spacer(minLength: 0)

            Text(snapshot.summary.compactSummaryText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("groupedTotalSummary")

            Button {
                browser.collapseAllGroups(in: snapshot)
            } label: {
                Image(systemName: "rectangle.compress.vertical")
            }
            .buttonStyle(.borderless)
            .help("折叠全部分组")
            .accessibilityLabel("折叠全部分组")
            .accessibilityIdentifier("collapseAllGroups")

            Button {
                browser.expandAllGroups()
            } label: {
                Image(systemName: "rectangle.expand.vertical")
            }
            .buttonStyle(.borderless)
            .help("展开全部分组")
            .accessibilityLabel("展开全部分组")
            .accessibilityIdentifier("expandAllGroups")

            Button {
                browser.clearGrouping()
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .help("取消分组")
            .accessibilityLabel("取消分组")
            .accessibilityIdentifier("clearGroupingButton")
        }
        .font(.caption)
        .padding(.horizontal, FolioVisualStyle.Spacing.medium)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private var groupSummary: String {
        "分组：" + browser.groupSpec.levels.map(\.key.title).joined(separator: " / ")
    }
}

// MARK: - Collapsible Group Header Row

struct GroupHeaderRow: View {
    let browser: BrowserState
    let node: GroupNode
    let isCollapsed: Bool
    let depth: Int
    let selectionState: GroupSelectionState
    let snapshot: GroupedSnapshot

    var body: some View {
        let key = node.path.accessibilityKey
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            if depth > 1 {
                Spacer().frame(width: CGFloat(depth - 1) * 16)
            }

            Button {
                browser.toggleGroupSelection(node.path, in: snapshot)
            } label: {
                Image(systemName: selectionState.systemImage)
                    .foregroundStyle(selectionState == .none ? Color.secondary : Color.accentColor)
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(selectionState.accessibilityLabel)：\(node.value.displayTitle)")
            .accessibilityValue(selectionState.rawValue)
            .accessibilityIdentifier("groupSelect.\(key)")
            .help("选择或取消选择此分组内的全部项目（折叠时同样生效）")

            Button {
                browser.toggleGroupCollapsed(node.path)
            } label: {
                HStack(spacing: FolioVisualStyle.Spacing.small) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)

                    if node.value.isNull {
                        Image(systemName: "questionmark.circle.dashed")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    } else if node.key.systemImage == "tag" {
                        Image(systemName: "tag.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }

                    Text(node.value.displayTitle)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(node.value.isNull ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if node.value.isNull {
                        Text("空值组")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(isCollapsed ? "展开" : "折叠")分组 \(node.value.displayTitle)")
            .accessibilityValue(isCollapsed ? "已折叠" : "已展开")
            .accessibilityIdentifier("groupToggle.\(key)")

            Spacer(minLength: FolioVisualStyle.Spacing.small)

            Text(node.summary.compactSummaryText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("groupSummary.\(key)")
                .help(summaryTooltip)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, FolioVisualStyle.Spacing.small)
        .background(node.value.isNull ? Color.secondary.opacity(0.08) : Color.primary.opacity(0.035),
                    in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("groupHeader.\(key)")
    }

    private var summaryTooltip: String {
        var lines = ["共 \(node.summary.itemCount) 项"]
        if node.summary.hasAvailableSize {
            var line = "总大小：\(node.summary.sizeLabel)"
            if node.summary.sizeUnknownCount > 0 {
                line += "（另有 \(node.summary.sizeUnknownCount) 项大小未知）"
            }
            lines.append(line)
        }
        if node.summary.hasAvailableDuration {
            var line = "总时长：\(node.summary.durationLabel)"
            if node.summary.durationUnknownCount > 0 {
                line += "（另有 \(node.summary.durationUnknownCount) 项无时长信息）"
            }
            lines.append(line)
        }
        if isCollapsed {
            lines.append("已折叠，统计与组内选区不受影响")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Sort & Group Popover Panel

struct SortGroupPanelView: View {
    @Bindable var browser: BrowserState
    let items: [BrowserItem]

    @State private var draggedSortKeyID: UUID?
    @State private var draggedGroupLevelID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("列排序与分组", systemImage: "arrow.up.arrow.down.square")
                    .font(.headline)
                Spacer()
                Button("完成") {
                    browser.showsSortGroupPanel = false
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("closeSortGroupPanel")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !browser.canSortAndGroupLocally {
                        Label(
                            browser.flatOptions != nil
                                ? "平铺模式使用目录来源分组与当前升降序"
                                : "分页大目录暂不在本地重排未加载页",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    sortSection
                    Divider()
                    groupSection
                    Divider()
                    queryOptionsSection
                }
                .padding(14)
            }
            .frame(maxHeight: 330)
        }
        .frame(width: 400)
        .accessibilityIdentifier("sortGroupPanel")
    }

    // MARK: - Sort Chain Section

    private var sortSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("排序优先级")
                    .font(.subheadline.weight(.semibold))
                Text("（拖动或用箭头调整顺序）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                addSortKeyMenu
            }

            HStack(spacing: 8) {
                Picker("文件夹", selection: Binding(
                    get: { browser.sortSpec.directoryPlacement },
                    set: { browser.setDirectoryPlacement($0) }
                )) {
                    ForEach(DirectoryPlacement.allCases, id: \.self) { placement in
                        Text(placement.title).tag(placement)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("directoryPlacementPicker")

                Picker("空值", selection: Binding(
                    get: { browser.sortSpec.nullPlacement },
                    set: { browser.setSortNullPlacement($0) }
                )) {
                    ForEach(NullPlacement.allCases, id: \.self) { placement in
                        Text(placement.title).tag(placement)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("nullPlacementPicker")
            }
            .controlSize(.small)

            VStack(spacing: 6) {
                ForEach(Array(browser.sortSpec.keys.enumerated()), id: \.element.id) { index, entry in
                    sortKeyRow(entry, index: index, total: browser.sortSpec.keys.count)
                        .onDrag {
                            draggedSortKeyID = entry.id
                            return NSItemProvider(object: entry.id.uuidString as NSString)
                        }
                        .onDrop(of: [UTType.text], delegate: ReorderDropDelegate(
                            targetID: entry.id,
                            draggedID: $draggedSortKeyID,
                            move: { sourceID, targetID in
                                guard let from = browser.sortSpec.keys.firstIndex(where: { $0.id == sourceID }),
                                      let to = browser.sortSpec.keys.firstIndex(where: { $0.id == targetID }),
                                      from != to else { return }
                                browser.moveSortKeys(
                                    fromOffsets: IndexSet(integer: from),
                                    toOffset: to > from ? to + 1 : to
                                )
                            }
                        ))
                }
            }

            HStack {
                if !browser.sortSpec.isDefault {
                    Button("恢复默认排序") {
                        browser.resetSortSpec()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("resetSortSpecButton")
                }
                Spacer()
                if browser.sortSpec.randomSeed != nil {
                    Button("重新随机", systemImage: "shuffle") {
                        browser.reshuffleRandomSort()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("panelReshuffleButton")
                }
            }
        }
    }

    private func sortKeyRow(_ entry: SortKeySpec, index: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("拖动调整优先级")

                Text("\(index + 1)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .frame(width: 16, height: 16)
                    .background(.quaternary, in: Circle())

                Image(systemName: entry.key.systemImage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(entry.key.title)
                    .font(.callout.weight(.medium))

                Spacer(minLength: 0)

                Button {
                    browser.moveSortKey(id: entry.id, by: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .accessibilityLabel("提高 \(entry.key.title) 优先级")
                .accessibilityIdentifier("sortKeyUp.\(index)")

                Button {
                    browser.moveSortKey(id: entry.id, by: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == total - 1)
                .accessibilityLabel("降低 \(entry.key.title) 优先级")
                .accessibilityIdentifier("sortKeyDown.\(index)")

                Button {
                    browser.toggleSortKeyDirection(id: entry.id)
                } label: {
                    Image(systemName: entry.direction.symbol)
                        .frame(width: 16)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("当前\(entry.direction.title)，点击切换")
                .accessibilityLabel("切换 \(entry.key.title) 方向")
                .accessibilityValue(entry.direction.title)
                .accessibilityIdentifier("sortKeyDirection.\(index)")

                if total > 1 {
                    Button {
                        browser.removeSortKey(id: entry.id)
                    } label: {
                        Image(systemName: "xmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("移除 \(entry.key.title) 排序")
                    .accessibilityIdentifier("sortKeyRemove.\(index)")
                }
            }

            HStack(spacing: 8) {
                sortKeyDetailControls(entry, index: index)
                Spacer(minLength: 0)
                Menu {
                    Button("跟随全局（\(browser.sortSpec.nullPlacement.shortTitle)）") {
                        browser.setSortKeyNullPlacement(id: entry.id, nulls: nil)
                    }
                    Button("空值置顶") {
                        browser.setSortKeyNullPlacement(id: entry.id, nulls: .first)
                    }
                    Button("空值置底") {
                        browser.setSortKeyNullPlacement(id: entry.id, nulls: .last)
                    }
                } label: {
                    Text(entry.nulls.map { "空值：\($0.shortTitle)" } ?? "空值：全局")
                        .font(.caption2)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityIdentifier("sortKeyNulls.\(index)")
            }
            .padding(.leading, 24)
        }
        .padding(8)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sortKeyRow.\(index)")
    }

    @ViewBuilder
    private func sortKeyDetailControls(_ entry: SortKeySpec, index: Int) -> some View {
        switch entry.key {
        case let .name(mode, extensionMode):
            Picker("", selection: Binding(
                get: { mode },
                set: { newMode in
                    browser.updateSortKey(id: entry.id) {
                        $0 = .name(mode: newMode, extensionMode: extensionMode)
                    }
                }
            )) {
                ForEach(NameSortMode.allCases, id: \.self) { m in
                    Text(m.title).tag(m)
                }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(maxWidth: 88)
            .accessibilityIdentifier("sortNameMode.\(index)")

            Picker("", selection: Binding(
                get: { extensionMode },
                set: { newExt in
                    browser.updateSortKey(id: entry.id) {
                        $0 = .name(mode: mode, extensionMode: newExt)
                    }
                }
            )) {
                ForEach(ExtensionMode.allCases, id: \.self) { m in
                    Text(m.title).tag(m)
                }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(maxWidth: 108)
            .accessibilityIdentifier("sortExtensionMode.\(index)")

        case let .extension(caseSensitive):
            Toggle("区分大小写", isOn: Binding(
                get: { caseSensitive },
                set: { val in
                    browser.updateSortKey(id: entry.id) {
                        $0 = .extension(caseSensitive: val)
                    }
                }
            ))
            .font(.caption2)
            .controlSize(.mini)

        case let .attribute(id, label, textMode):
            Picker("", selection: Binding(
                get: { textMode },
                set: { newMode in
                    browser.updateSortKey(id: entry.id) {
                        $0 = .attribute(id: id, label: label, textMode: newMode)
                    }
                }
            )) {
                ForEach(NameSortMode.allCases, id: \.self) { m in
                    Text(m.title).tag(m)
                }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(maxWidth: 88)

        case let .random(seed):
            Text("种子 \(String(seed, radix: 16).prefix(8))")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            Button("重洗") {
                browser.reshuffleRandomSort()
            }
            .buttonStyle(.borderless)
            .font(.caption2)

        default:
            EmptyView()
        }
    }

    private var addSortKeyMenu: some View {
        Menu {
            Button("名称（自然序）") { browser.addSortKey(.name(mode: .natural, extensionMode: .include)) }
            Button("名称（中文拼音）") { browser.addSortKey(.name(mode: .pinyin, extensionMode: .include)) }
            Button("扩展名") { browser.addSortKey(.extension(caseSensitive: false)) }
            Button("类型") { browser.addSortKey(.kind) }
            Button("大小") { browser.addSortKey(.size, direction: .desc) }
            Button("修改时间") { browser.addSortKey(.modified, direction: .desc) }
            if browser.isArchiveListing {
                ForEach(ArchiveColumn.allCases, id: \.self) { field in
                    Button(field.title) { browser.addSortKey(.archive(field), direction: .desc) }
                }
            } else {
                Button("创建时间") { browser.addSortKey(.created, direction: .desc) }
                Button("评分（属性）") { browser.addSortKey(.attribute(id: "rating", label: "评分"), direction: .desc) }
            }
            Divider()
            if browser.collectionID != nil {
                Button("手动顺序") { browser.addSortKey(.manual) }
            }
            Button("随机快照") { browser.addSortKey(.random(seed: SortCollation.generateRandomSeed())) }
        } label: {
            Label("添加条件", systemImage: "plus")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(browser.sortSpec.keys.count >= SortSpec.maxKeys)
        .accessibilityIdentifier("addSortKeyMenu")
    }

    // MARK: - Multi-Level Grouping Section

    private var groupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("多级分组")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                addGroupKeyMenu
            }

            HStack(spacing: 8) {
                Picker("空值分组", selection: Binding(
                    get: { browser.groupSpec.nullPlacement },
                    set: { browser.setGroupNullPlacement($0) }
                )) {
                    ForEach(NullPlacement.allCases, id: \.self) { placement in
                        Text(placement.title).tag(placement)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .accessibilityIdentifier("groupNullPlacementPicker")

                Spacer(minLength: 0)

                if browser.groupSpec.isGrouped {
                    Button("折叠全部") {
                        browser.collapseAllGroups(in: browser.groupedSnapshot(for: items))
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("panelCollapseAllGroups")

                    Button("展开全部") {
                        browser.expandAllGroups()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("panelExpandAllGroups")
                }
            }

            if browser.groupSpec.levels.isEmpty {
                Text("未启用分组，点击「添加层级」可按类型、扩展名、时间、大小区间、标签等递归分组。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(browser.groupSpec.levels.enumerated()), id: \.element.id) { index, level in
                        groupLevelRow(level, index: index, total: browser.groupSpec.levels.count)
                            .onDrag {
                                draggedGroupLevelID = level.id
                                return NSItemProvider(object: level.id.uuidString as NSString)
                            }
                            .onDrop(of: [UTType.text], delegate: ReorderDropDelegate(
                                targetID: level.id,
                                draggedID: $draggedGroupLevelID,
                                move: { sourceID, targetID in
                                    guard let from = browser.groupSpec.levels.firstIndex(where: { $0.id == sourceID }),
                                          let to = browser.groupSpec.levels.firstIndex(where: { $0.id == targetID }),
                                          from != to else { return }
                                    browser.moveGroupLevels(
                                        fromOffsets: IndexSet(integer: from),
                                        toOffset: to > from ? to + 1 : to
                                    )
                                }
                            ))
                    }
                }

                HStack {
                    Button("取消分组") {
                        browser.clearGrouping()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("panelClearGrouping")
                    Spacer()
                }
            }
        }
    }

    private func groupLevelRow(_ level: GroupKeySpec, index: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("L\(index + 1)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())

                Image(systemName: level.key.systemImage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(level.key.title)
                    .font(.callout.weight(.medium))

                Spacer(minLength: 0)

                Button {
                    browser.moveGroupLevel(id: level.id, by: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .accessibilityIdentifier("groupLevelUp.\(index)")

                Button {
                    browser.moveGroupLevel(id: level.id, by: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == total - 1)
                .accessibilityIdentifier("groupLevelDown.\(index)")

                Button {
                    browser.toggleGroupLevelDirection(id: level.id)
                } label: {
                    Image(systemName: level.direction.symbol)
                        .frame(width: 16)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .accessibilityIdentifier("groupLevelDirection.\(index)")

                Button {
                    browser.removeGroupLevel(id: level.id)
                } label: {
                    Image(systemName: "xmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("groupLevelRemove.\(index)")
            }

            HStack(spacing: 8) {
                groupLevelDetailControls(level, index: index)
                Spacer(minLength: 0)
                Menu {
                    Button("跟随全局（\(browser.groupSpec.nullPlacement.shortTitle)）") {
                        browser.setGroupLevelNullPlacement(id: level.id, nulls: nil)
                    }
                    Button("空值置顶") {
                        browser.setGroupLevelNullPlacement(id: level.id, nulls: .first)
                    }
                    Button("空值置底") {
                        browser.setGroupLevelNullPlacement(id: level.id, nulls: .last)
                    }
                } label: {
                    Text(level.nulls.map { "空值：\($0.shortTitle)" } ?? "空值：全局")
                        .font(.caption2)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityIdentifier("groupLevelNulls.\(index)")
            }
            .padding(.leading, 24)
        }
        .padding(8)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("groupLevelRow.\(index)")
    }

    @ViewBuilder
    private func groupLevelDetailControls(_ level: GroupKeySpec, index: Int) -> some View {
        switch level.key {
        case let .extension(caseSensitive):
            Toggle("区分大小写", isOn: Binding(
                get: { caseSensitive },
                set: { val in
                    browser.updateGroupLevel(id: level.id) { $0 = .extension(caseSensitive: val) }
                }
            ))
            .font(.caption2)
            .controlSize(.mini)

        case let .modified(bucket):
            Picker("", selection: Binding(
                get: { bucket },
                set: { b in
                    browser.updateGroupLevel(id: level.id) { $0 = .modified(bucket: b) }
                }
            )) {
                ForEach(TimeBucket.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(maxWidth: 80)

        case let .created(bucket):
            Picker("", selection: Binding(
                get: { bucket },
                set: { b in
                    browser.updateGroupLevel(id: level.id) { $0 = .created(bucket: b) }
                }
            )) {
                ForEach(TimeBucket.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(maxWidth: 80)

        case let .tag(mode):
            Picker("", selection: Binding(
                get: { mode },
                set: { m in
                    browser.updateGroupLevel(id: level.id) { $0 = .tag(mode: m) }
                }
            )) {
                ForEach(TagGroupMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(maxWidth: 96)

        default:
            EmptyView()
        }
    }

    private var addGroupKeyMenu: some View {
        Menu {
            Button("类型") { browser.addGroupLevel(.kind) }
            Button("扩展名") { browser.addGroupLevel(.extension(caseSensitive: false)) }
            Button("修改时间（按月）") { browser.addGroupLevel(.modified(bucket: .month), direction: .desc) }
            Button("修改时间（按日）") { browser.addGroupLevel(.modified(bucket: .day), direction: .desc) }
            Button("修改时间（按年）") { browser.addGroupLevel(.modified(bucket: .year), direction: .desc) }
            if !browser.isArchiveListing {
                Button("创建时间（按月）") { browser.addGroupLevel(.created(bucket: .month), direction: .desc) }
            }
            Button("大小区间") { browser.addGroupLevel(.size) }
            if !browser.isArchiveListing {
                if !browser.isLive {
                    Button("标签") { browser.addGroupLevel(.tag(mode: .first)) }
                }
                Button("所在目录") { browser.addGroupLevel(.parent) }
                Button("评分（属性）") { browser.addGroupLevel(.attribute(id: "rating", label: "评分"), direction: .desc) }
            }
        } label: {
            Label("添加层级", systemImage: "plus")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(browser.groupSpec.levels.count >= GroupSpec.maxLevels)
        .accessibilityIdentifier("addGroupKeyMenu")
    }

    // MARK: - Integrated Query Options Section

    private var queryOptionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("查询与显示选项")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 14) {
                Toggle("显示隐藏项目", isOn: Binding(
                    get: { browser.showsHiddenItems },
                    set: { value in
                        if browser.showsHiddenItems != value { browser.toggleHiddenItems() }
                    }
                ))
                .accessibilityIdentifier("panelToggleHidden")

                Toggle("快速定位模式", isOn: Binding(
                    get: { browser.isQuickFind },
                    set: { value in
                        if browser.isQuickFind != value { browser.toggleQuickFind() }
                    }
                ))
                .accessibilityIdentifier("panelToggleQuickFind")
            }
            .font(.caption)

            if browser.isLive {
                BrowserFilterMenu(browser: browser)
            }
        }
    }
}

// MARK: - Drag-to-Reorder Delegate

private struct ReorderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggedID: UUID?
    let move: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let sourceID = draggedID, sourceID != targetID else { return }
        move(sourceID, targetID)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
