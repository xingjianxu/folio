#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

struct SettingsHistoryView: View {
    enum Presentation: Identifiable {
        case settings, importTheme, saveTheme
        var id: Self { self }
    }

    private enum Mode: String, CaseIterable {
        case history = "变更历史", importing = "导入设置", exporting = "导出设置"
    }

    let store: SettingsStore
    private let themeOnly: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var revision: UUID?
    @State private var keys: Set<SettingKey> = []
    @State private var archive: SettingsArchive?
    @State private var filename = ""
    @State private var groups: Set<SettingGroup> = []
    @State private var busy = false
    @State private var failure: String?

    init(store: SettingsStore, presentation: Presentation) {
        self.store = store
        themeOnly = presentation != .settings
        switch presentation {
        case .settings: _mode = State(initialValue: .history)
        case .importTheme: _mode = State(initialValue: .importing)
        case .saveTheme: _mode = State(initialValue: .exporting)
        }
    }

    private var selectedGroups: Set<SettingGroup> { themeOnly ? [.appearance] : groups }

    private var change: SettingsChange? {
        store.changes.first { $0.id == revision }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("配置方案 · \(store.active.name)").font(.headline).lineLimit(1)
            if themeOnly {
                Text(mode == .exporting ? "保存主题" : "导入主题").font(.title3)
                Text("主题仅包含外观设置，不影响布局、快捷键或其他功能。").foregroundStyle(.secondary)
            } else {
                Picker("操作", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .onChange(of: mode) {
                    groups = []
                    failure = nil
                }
            }
            switch mode {
            case .history: history
            case .importing:
                HStack {
                    Button("选择设置文件…") { Task { await choose() } }
                    Text(verbatim: filename).lineLimit(1).truncationMode(.middle)
                }
                if let archive {
                    if themeOnly {
                        themePreview(values: archive.values)
                    } else {
                        Text("确认后仅更新勾选分类中列出的设置。").foregroundStyle(.secondary)
                        categories(archive.groups, values: archive.values)
                    }
                } else {
                    ContentUnavailableView("请选择 Folio 导出的设置 JSON", systemImage: "doc.badge.arrow.up")
                }
            case .exporting:
                if themeOnly {
                    themePreview()
                } else {
                    Text("导出所选分类的当前值，包括默认值。文件不含方案名称、历史或凭据。")
                        .foregroundStyle(.secondary)
                    categories(SettingGroup.allCases)
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                actions.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 450)
        .disabled(busy)
        .onAppear { revision = store.changes.first?.id }
    }

    @ViewBuilder
    private var history: some View {
        if let warning = store.historyWarning {
            Label(warning, systemImage: "exclamationmark.triangle")
        }
        if store.changes.isEmpty {
            ContentUnavailableView("此方案还没有设置变更", systemImage: "clock.arrow.circlepath")
        } else {
            Picker("变更时间", selection: $revision) {
                ForEach(store.changes) { entry in
                    let timestamp = entry.date.formatted(date: .numeric, time: .standard)
                    let names = SettingKey.allCases.filter { entry.previous[$0] != nil }.map { $0.definition.title }
                    let summary = names.count > 2 ? "\(names.first ?? "") 等 \(names.count) 项" : names.joined(separator: "、")
                    Text("\(timestamp) · \(summary)").lineLimit(1).tag(Optional(entry.id))
                }
            }
            .onChange(of: revision) { keys = [] }
            Text("保留最近 \(SettingsHistory.limit) 次变更。勾选要恢复的设置，右侧为变更前的值。")
                .foregroundStyle(.secondary)
            List {
                if let change {
                    ForEach(SettingKey.allCases) { key in
                        if let previous = change.previous[key] {
                            Toggle(isOn: selection(key, in: $keys)) {
                                HStack {
                                    Text(key.definition.title)
                                    Spacer()
                                    Text(comparison(key, previous)).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(previous == store.active[key])
                            .accessibilityIdentifier("history-" + key.rawValue)
                        }
                    }
                }
            }
            .toggleStyle(.checkbox)
        }
    }

    private func themePreview(values: [SettingKey: SettingValue]? = nil) -> some View {
        List {
            ForEach(SettingKey.allCases.filter { $0.definition.group == .appearance }) { key in
                if let values {
                    if let value = values[key] {
                        LabeledContent(key.definition.title, value: comparison(key, value))
                    }
                } else {
                    LabeledContent(key.definition.title, value: key.title(for: store.active[key]))
                }
            }
        }
        .accessibilityIdentifier("theme-preview")
    }

    private func categories(_ options: [SettingGroup], values: [SettingKey: SettingValue]? = nil) -> some View {
        List {
            BackupCategorySelection(options: options, selected: $groups, prefix: "transfer-", detail: { group in
                SettingKey.allCases.compactMap { key -> String? in
                    guard key.definition.group == group else { return nil }
                    if let values {
                        guard let value = values[key] else { return nil }
                        return "\(key.definition.title)  \(comparison(key, value))"
                    }
                    return "\(key.definition.title)  \(key.title(for: store.active[key]))"
                }.joined(separator: "，")
            }) { $0.rawValue }
        }
        .toggleStyle(.checkbox)
    }

    private func comparison(_ key: SettingKey, _ value: SettingValue) -> String {
        "\(key.title(for: store.active[key])) → \(key.title(for: value))"
    }

    private func selection(_ key: SettingKey, in set: Binding<Set<SettingKey>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(key) }, set: { enabled in
            if enabled { set.wrappedValue.insert(key) } else { set.wrappedValue.remove(key) }
        })
    }

    @ViewBuilder
    private var actions: some View {
        switch mode {
        case .history:
            Button("恢复所选项") {
                if let change { apply { try store.restore(change.id, keys: keys) } }
            }
            .disabled(keys.isEmpty || change == nil)
        case .importing:
            Button("确认导入") {
                if let archive { apply { try store.importSettings(archive, groups: selectedGroups, into: store.active.id) } }
            }
            .disabled(selectedGroups.isEmpty || archive == nil)
        case .exporting:
            Button("导出…") { Task { await export() } }
                .disabled(selectedGroups.isEmpty)
        }
    }

    private func apply(_ action: () throws -> Void) {
        do {
            try action()
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func choose() async {
        busy = true
        defer { busy = false }
        guard let url = await BackupFilePanel.choose() else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        groups = []
        archive = nil
        filename = url.lastPathComponent
        failure = nil
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576 else {
                throw SettingsError.readFailed
            }
            let selection = try SettingsArchive(json: Data(contentsOf: url))
            if themeOnly && !selection.groups.contains(.appearance) {
                failure = "此文件未包含外观设置，请选择主题或包含外观的设置文件。"
                return
            }
            archive = selection
        } catch {
            failure = (error as? SettingsError ?? .readFailed).localizedDescription
        }
    }

    private func export() async {
        busy = true
        defer { busy = false }
        let name = themeOnly ? "Folio 主题.json" : "Folio 设置.json"
        guard let url = await BackupFilePanel.destination(named: name, type: .json) else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        apply { try store.exportSettings(selectedGroups, to: url) }
    }
}

private extension SettingKey {
    func title(for value: SettingValue) -> String {
        switch value {
        case .locationItems(let items): return items.visible.isEmpty ? "全部隐藏" : items.enabled.map(\.title).joined(separator: "、")
        case .contextMenus(let menus): return "已修改 \(menus.overrides.count) 个右键菜单"
        case .pointerMappings(let mappings): return "\(mappings.count) 条自定义鼠标映射"
        case .shortcuts(let tables): return "\(tables.rows.count) 个快捷键绑定"
        case .formatting(let rules): return "\(rules.count) 条格式规则"
        case .visibility(let layers): return "\(layers.count) 个范围，\(layers.reduce(0) { $0 + $1.rules.count }) 条规则"
        case .flag(let enabled): return enabled ? "开" : "关"
        case .integer(let number): return String(number)
        case .choice(let id):
            guard case .picker(_, let options) = definition.control else { return id }
            return options.first { $0.id == id }?.title ?? id
        }
    }
}
#endif
