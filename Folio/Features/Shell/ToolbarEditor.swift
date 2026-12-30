import SwiftUI
import UniformTypeIdentifiers

struct ToolbarEditor: View {
    let scope: ToolbarStore.Scope
    let spaceName: String
    let store: ToolbarStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ToolbarLayout
    @State private var editingExtra = false
    @State private var defaultExtra = ExtraToolbar()
    @State private var forPane: Bool
    @State private var failure: String?
    @State private var importing = false
    @State private var exporting = false

    init(scope: ToolbarStore.Scope, spaceName: String, store: ToolbarStore) {
        self.scope = scope
        self.spaceName = spaceName
        self.store = store
        let layout = store.resolved(scope) ?? ToolbarLayout()
        _draft = State(initialValue: layout)
        _forPane = State(initialValue: store[scope] != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("编辑工具栏").font(.headline)
                Spacer()
                Picker("应用于", selection: $forPane) {
                    Text("当前空间 · \(spaceName)").tag(false)
                    Text("仅当前面板").tag(true)
                }
                .fixedSize()
                .disabled(store[scope] != nil)
            }
            HStack {
                Picker("编辑", selection: $editingExtra) {
                    Text("主工具栏").tag(false)
                    Text("附加工具栏").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle("显示活动栏", isOn: Binding(
                    get: { draft.showsActivity == true },
                    set: { draft.showsActivity = $0 }
                ))
            }
            if editingExtra {
                let extra = Binding(get: { draft.extra ?? defaultExtra }, set: { draft.extra = $0 })
                ExtraToolbarOptions(extra: extra)
                ToolbarEntriesEditor(mode: extra.mode, entries: extra.entries)
            } else {
                ToolbarEntriesEditor(mode: $draft.mode, entries: $draft.entries)
            }
            Text(editingExtra
                 ? "拖动列表项调整顺序。面板设置优先于空间设置。"
                 : "拖动调整顺序。导航按钮显示在各面板的地址栏旁，其他工具和“视图”菜单在标题栏。")
                .foregroundStyle(.secondary)
            if store.readError {
                Text("无法读取工具栏配置。请检查 toolbars.json 并重新启动。").foregroundStyle(.red)
            } else if let failure {
                Text(failure).foregroundStyle(.red)
            }
            HStack {
                Button(forPane && store[scope.parent] != nil ? "跟随空间" : "恢复默认") {
                    commit(nil)
                }
                .disabled(store.readError)
                Button("导入…") { importing = true }
                Button("导出…") { exporting = true }.disabled(!draft.isValid)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { commit(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.readError || !draft.isValid)
            }
        }
        .padding(20)
        .frame(width: 620, height: editingExtra ? 590 : 530)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                draft = try ToolbarLayout.decode(Data(contentsOf: url))
                failure = nil
            } catch {
                failure = "无法导入，请检查 JSON 格式和内置命令名称。"
            }
        }
        .fileExporter(isPresented: $exporting, document: ToolbarFile(layout: draft),
                      contentType: .json, defaultFilename: "Folio Toolbar") { result in
            if case .failure = result { failure = "无法导出工具栏配置。" }
        }
    }

    private func commit(_ layout: ToolbarLayout?) {
        do {
            try store.save(layout, for: forPane ? scope : scope.parent)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct ExtraToolbarOptions: View {
    @Binding var extra: ExtraToolbar

    var body: some View {
        HStack {
            Picker("位置", selection: $extra.placement) {
                Text("隐藏").tag(ExtraToolbar.Placement.hidden)
                Text("顶部").tag(ExtraToolbar.Placement.top)
                Text("底部").tag(ExtraToolbar.Placement.bottom)
                Text("左侧").tag(ExtraToolbar.Placement.left)
                Text("右侧").tag(ExtraToolbar.Placement.right)
                Text("浮动").tag(ExtraToolbar.Placement.floating)
            }
            .accessibilityIdentifier("extraPlacement")
            Picker(extra.placement.vertical ? "列数" : "行数", selection: $extra.rows) {
                ForEach(1...3, id: \.self) { Text(String($0)) }
            }
            .accessibilityIdentifier("extraRows")
            Picker("条件", selection: $extra.selection) {
                Text("始终显示").tag(ExtraToolbar.Selection.always)
                Text("有选择时").tag(ExtraToolbar.Selection.any)
                Text("选中多项时").tag(ExtraToolbar.Selection.multiple)
            }
            .accessibilityIdentifier("extraSelection")
        }
        Picker("浏览面板", selection: $extra.view) {
            Text("所有视图").tag(FileViewKind?.none)
            ForEach(FileViewKind.allCases, id: \.self) { kind in
                Text(kind.displayTitle).tag(Optional(kind))
            }
        }
        if !extra.isValid { Text("请至少添加一个命令。").foregroundStyle(.red) }
    }


}

private struct ToolbarEntriesEditor: View {
    @Binding var mode: ToolbarLayout.Mode
    @Binding var entries: [ToolbarEntry]
    @State private var selection: ToolbarEntry.ID?

    var body: some View {
        Group {
            Picker("显示", selection: $mode) {
                Text("跟随偏好").tag(ToolbarLayout.Mode.automatic)
                Text("仅图标").tag(ToolbarLayout.Mode.icons)
                Text("仅文字").tag(ToolbarLayout.Mode.labels)
                Text("图标和文字").tag(ToolbarLayout.Mode.both)
            }
            .pickerStyle(.segmented)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading) {
                    List(selection: $selection) {
                        ForEach(entries) { entry in
                            let label = entry.label()
                            HStack {
                                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                                Label(label.title, systemImage: label.symbol)
                                    .lineLimit(1)
                                Spacer()
                                if entry.kind == .menu { Image(systemName: "chevron.down") }
                            }
                            .contentShape(Rectangle())
                            .tag(entry.id)
                        }
                        .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.bordered)
                    HStack {
                        Menu("添加") {
                            Menu("命令按钮") { actions { add(.button($0)) } }
                            Button("下拉分组") { add(.init(.menu, actions: [.selectAll, .clearSelection])) }
                            Button("分隔线") { add(.init(.divider)) }
                            Button("弹性空间") { add(.init(.space)) }
                        }
                        Button("移除") {
                            entries.removeAll { $0.id == selection }
                            selection = entries.first?.id
                        }
                        .disabled(selection == nil)
                    }
                }
                .frame(width: 245)
                VStack(alignment: .leading, spacing: 12) {
                    if let index = entries.firstIndex(where: { $0.id == selection }),
                       !entries[index].actions.isEmpty {
                        ToolbarEntryEditor(entry: $entries[index])
                            .id(selection)
                    } else {
                        Text("选择命令按钮或分组以编辑名称和图标。")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: entries.map(\.id), initial: true) {
            if !entries.contains(where: { $0.id == selection }) { selection = entries.first?.id }
        }
    }

    private func add(_ entry: ToolbarEntry) {
        entries.append(entry)
        selection = entry.id
    }
}

private struct ToolbarEntryEditor: View {
    @Binding var entry: ToolbarEntry

    var body: some View {
        let base = entry.defaultLabel
        Text(base.title).font(.headline)
        LabeledContent("名称") {
            TextField(base.title, text: $entry.title)
                .accessibilityIdentifier("toolbar-title")
        }
        if entry.title.count > 32 { Text("名称最多 32 个字符。").foregroundStyle(.red) }
        Picker("图标", selection: $entry.symbol) {
            Label("默认", systemImage: base.symbol).tag("")
            ForEach(ToolbarEntry.symbols, id: \.self) { name in
                Image(systemName: name).tag(name)
            }
        }
        Toggle("隐藏不可用的命令", isOn: $entry.hideUnavailable)
        if entry.kind == .menu {
            Menu("添加到分组") { actions(excluding: entry.actions) { entry.actions.append($0) } }
            List {
                ForEach(entry.actions, id: \.self) { action in
                    let label = action.label()
                    HStack {
                        Label(label.title, systemImage: label.symbol)
                        Spacer()
                        Button("移除", systemImage: "minus.circle") { entry.actions.removeAll { $0 == action } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(entry.actions.count == 1)
                    }
                }
                .onMove { entry.actions.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered)
        }
    }
}

@MainActor
private func actions(excluding used: [ToolbarAction] = [], add: @escaping (ToolbarAction) -> Void) -> some View {
    ForEach(ToolbarAction.allCases.filter { $0 != .commandCenter && !used.contains($0) }, id: \.self) { action in
        let label = action.label()
        Button(label.title, systemImage: label.symbol) { add(action) }
    }
}

private struct ToolbarFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let layout: ToolbarLayout

    init(layout: ToolbarLayout) { self.layout = layout }

    init(configuration: ReadConfiguration) throws {
        layout = try ToolbarLayout.decode(configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try JSONEncoder().encode(layout))
    }
}


extension FileViewKind {
    var displayTitle: String {
        switch self {
        case .list: "列表"
        case .compact: "紧凑排列"
        case .grid: "图标网格"
        case .columns: "分栏浏览"
        case .gallery: "画廊"
        case .masonry: "瀑布流"
        case .board: "看板"
        case .calendar: "日历"
        case .timeline: "时间线"
        case .canvas: "画布"
        case .map: "地图"
        case .graph: "关系图"
        case .treemap: "矩形树图"
        }
    }
}
