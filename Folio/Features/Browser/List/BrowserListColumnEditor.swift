import SwiftUI

struct BrowserListColumnEditor: View {
    let browser: BrowserState
    let views: BrowserViews?
    private let viewID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var columns: [FileListColumn]
    @State private var error: String?
    @State private var nameWidth: Int?

    init(browser: BrowserState, views: BrowserViews? = nil) {
        self.browser = browser
        self.views = views
        viewID = browser.namedViewID
        #if os(macOS)
        _nameWidth = State(initialValue: browser.listNameWidth ?? browser.displayedNameWidth)
        #else
        _nameWidth = State(initialValue: browser.listNameWidth)
        #endif
        _columns = State(initialValue: browser.isArchiveListing ? browser.archiveListColumns : browser.viewConfiguration.listColumns)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("列表列设置").font(.headline)
            Text("名称始终显示在最左侧。按住 ⇧ 滚动可查看超出窗口的列。")
                .font(.callout).foregroundStyle(.secondary)
            if browser.isArchiveListing {
                editor(fields: [], loading: false, missingSample: false)
                Text("列设置仅在本次压缩包浏览中有效。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                // One readable resource suffices to request the scoped field catalog.
                let sample = browser.visibleItems.first { $0.resource?.capabilities.read == true }
                LiveResultAttributes(browser: browser, rows: sample.map { [$0] } ?? [],
                                     project: browser.inspectorProjectScope) { session, _, loading, _ in
                    let fields = session?.listFields(project: browser.inspectorProjectScope) ?? []
                    editor(fields: fields, loading: loading, missingSample: sample == nil)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("恢复默认") { save(nil) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") { save(columns) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("saveListColumns")
            }
        }
        .padding(18)
        .frame(width: 430, height: 340)
    }

    private func editor(fields: [AttributeDefinitionRecord], loading: Bool, missingSample: Bool) -> some View {
        let choices = FileViewColumn.allCases.map { FileListColumn(.standard($0)) }
            + (browser.isArchiveListing ? ArchiveColumn.columns : fields.map { FileListColumn(.attribute($0.id)) })
        let selected = Set(columns.map(\.id))
        let hidden = choices.filter { !selected.contains($0.id) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                #if os(macOS)
                Stepper(value: Binding(get: { nameWidth ?? 240 }, set: { nameWidth = $0 }),
                        in: FileListColumn.nameWidths, step: 8) {
                    HStack {
                        Text("名称")
                        Spacer()
                        Text(nameWidth.map { "\($0) pt" } ?? "自动").monospacedDigit()
                    }
                }
                .controlSize(.small)
                #endif
                ForEach(columns) { column in
                    if let index = columns.firstIndex(where: { $0.id == column.id }) {
                        row(column, index: index, fields: fields)
                    }
                }
                Divider()
                if !hidden.isEmpty { Text("添加列").font(.subheadline.bold()) }
                ForEach(hidden) { column in
                    Button {
                        columns.insert(column, at: 0)
                    } label: {
                        Label(column.title(in: fields), systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("addColumn." + column.title(in: fields))
                }
                if loading { ProgressView("正在读取属性…").controlSize(.small) }
                if missingSample { Text("显示可读文件后可添加属性列。").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func row(_ column: FileListColumn, index: Int, fields: [AttributeDefinitionRecord]) -> some View {
        let title = column.title(in: fields)
        return HStack {
            Text(verbatim: title).lineLimit(1).help(title)
            if let field = fields.first(where: { $0.id == column.attributeID }), field.readOnly || field.valueType == .formula {
                Image(systemName: "lock").accessibilityLabel("只读")
            }
            Spacer()
            Stepper("\(column.width) pt", value: Binding(
                get: { column.width }, set: { value in
                    if let i = columns.firstIndex(where: { $0.id == column.id }) { columns[i].width = value }
                }), in: FileListColumn.widths, step: 8)
                .fixedSize().monospacedDigit()
            Button("左移", systemImage: "arrow.up") { columns.swapAt(index, index - 1) }
                .disabled(index == 0)
                .accessibilityIdentifier("moveColumnLeft." + title)
            Button("右移", systemImage: "arrow.down") { columns.swapAt(index, index + 1) }
                .disabled(index + 1 == columns.count)
                .accessibilityIdentifier("moveColumnRight." + title)
            Button("隐藏", systemImage: "minus.circle") { columns.remove(at: index) }
                .accessibilityIdentifier("hideColumn." + title)
        }
        .labelStyle(.iconOnly).controlSize(.small)
    }

    private func save(_ layout: [FileListColumn]?) {
        do {
            if browser.isArchiveListing {
                browser.listLayout = layout
                browser.listNameWidth = layout == nil ? nil : nameWidth
            } else if let views {
                try views.setListLayout(layout, viewID: viewID, nameWidth: nameWidth)
            } else {
                throw SavedViewStore.Problem.invalidSource
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
