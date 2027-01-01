#if os(macOS)
import SwiftUI

struct ShortcutSettingsView: View {
    let store: SettingsStore
    let target: SettingKey?
    @State private var query = ""
    @State private var editing = false
    @State private var action = BrowserCommand.commandCenter
    @State private var targetID: String?
    @State private var category = ""
    @State private var state = "全部"
    @State private var scope = ShortcutBinding.Scope.browser
    @State private var text = ""
    @State private var original: ShortcutBinding?
    @State private var recording = false
    @State private var occupied: [KeyboardShortcut] = []
    @State private var failure: String?
    @State private var busy = false
    @State private var importing: ShortcutArchive?
    @State private var resetting = false

    private var context: CommandContext? { ShortcutInput.Host.lastBrowser?.source?.commands }
    private var manualTagsAvailable: Bool { context.map { $0.tags != nil } ?? FolioConfiguration.usesSamples }
    // Keep the full catalog for decoding saved bindings. Existing unavailable
    // bindings can still be removed or reassigned.
    private var choices: [ShortcutCatalog.Entry] {
        manualTagsAvailable ? ShortcutCatalog.entries : ShortcutCatalog.entries.filter { !$0.command.requiresManualTags }
    }
    private func targets(for command: BrowserCommand) -> [ShortcutWindow.Target] {
        guard case let .window(kind, _) = command, kind.acceptsTarget, let context else { return [] }
        return context.window?.targets(kind, in: context) ?? []
    }
    private func targetName(_ command: BrowserCommand) -> String? {
        guard let id = command.targetID else { return nil }
        return targets(for: command).first { $0.id == id }?.title
    }
    private var rows: [ShortcutBinding] { store.active.shortcutOverrides.rows }
    private var draft: ShortcutBinding? {
        guard let keys = ShortcutNotation.parse(text), let command = action.targeting(targetID) else { return nil }
        return .init(command, keys, scope: scope)
    }

    private var conflicts: [ShortcutBinding] {
        guard let draft else { return [] }
        return rows.filter { $0 != original && draft.conflicts(with: $0) }
    }

    private var alreadyAssigned: Bool {
        guard let draft, original == nil else { return false }
        return rows.contains(draft)
    }

    private var problem: String? {
        if let failure { return failure }
        if action.requiresManualTags && !manualTagsAvailable { return "手动标签仅适用于样例文件。" }
        if text.isEmpty { return nil }
        guard let draft else { return "请输入 1–4 个按键，用空格分隔。例如 cmd+k 或 opt+cmd+j r。" }
        if draft.command.targetID != nil && targetName(draft.command) == nil { return "目标失效，请重新选择。" }
        if draft.needsRecording { return "无法确定符号对应的物理键。请录制按键，或写出 Shift 和美式键名。" }
        if let key = draft.keys.first(where: occupied.contains) {
            return "系统已占用“\(ShortcutNotation.title(key))”，请换一个键位。"
        }
        return ShortcutBinding.reserved(draft.keys)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section {
                    ForEach(SettingsPage.shortcuts.sections[0].keys) { key in
                        SettingRow(key: key, highlighted: target == key)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 154)
            VStack(spacing: 10) {
                HStack {
                    Picker("分类", selection: $category) {
                        Text("全部命令").tag("")
                        ForEach(Set(choices.map(\.category)).sorted(), id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 126)
                    Picker("状态", selection: $state) {
                        ForEach(["全部", "已绑定", "未绑定", "已修改", "目标失效", "系统冲突"], id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 94)
                    Spacer()
                    TextField("搜索命令或按键", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                        .accessibilityIdentifier("shortcut-search")
                    Button("添加快捷键", systemImage: "plus") { beginEditing(nil) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("add-shortcut")
                }
                if let failure, !editing {
                    Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                }
                bindings
                HStack {
                    Button("导入…") { Task { await exchange(export: false) } }
                    Button("导出…") { Task { await exchange(export: true) } }
                    Spacer()
                    Button("恢复默认键位…") { resetting = true }
                        .disabled(store.active.shortcutOverrides == .init())
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .disabled(busy)
        .sheet(isPresented: $editing, onDismiss: clear) {
            VStack(alignment: .leading, spacing: 16) {
                Text(original == nil ? "添加快捷键" : "编辑快捷键").font(.headline)
                edit
                if draft != nil { bindings.frame(height: 138) }
                HStack {
                    if let original {
                        Button("移除键位", role: .destructive) { save(rows.filter { $0 != original }) }
                    }
                    Spacer()
                    Button("取消") { editing = false }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 604)
        }
        .onChange(of: store.active.id) { query = ""; editing = false; importing = nil }
        .onAppear { occupied = SystemShortcut.occupied() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            occupied = SystemShortcut.occupied()
        }
        .alert("恢复 macOS 的默认键位？", isPresented: $resetting) {
            Button("取消", role: .cancel) {}
            Button("恢复默认值", role: .destructive) { save(ShortcutPreset.defaults) }
        } message: {
            Text("当前配置的自定义键位将被清除，其他偏好设置保持不变。")
        }
        .alert("替换 macOS 的全部键位？", isPresented: Binding(
            get: { importing != nil }, set: { if !$0 { importing = nil } }
        ), presenting: importing) { archive in
            Button("取消", role: .cancel) {}
            Button("确认导入") { save(archive.rows) }
        } message: { archive in
            Text(importSummary(archive))
        }
    }

    private func importSummary(_ archive: ShortcutArchive) -> String {
        let replacements = archive.rows.filter { incoming in
            rows.contains { incoming != $0 && incoming.conflicts(with: $0) }
        }
        let missing = archive.rows.filter { $0.command.targetID != nil && targetName($0.command) == nil }
        var lines = ["从“\(archive.name)”导入 \(archive.rows.count) 个键位，替换当前配置的全部自定义绑定。"]
        if !replacements.isEmpty {
            lines.append("重新分配 \(replacements.count) 个键位，包括 " + replacements.prefix(4).map(\.keyTitle).joined(separator: "、"))
        }
        if !missing.isEmpty { lines.append("当前有 \(missing.count) 个目标不可用，对应键位将停用。") }
        let legacy = archive.rows.filter(\.needsRecording)
        if !legacy.isEmpty { lines.append("有 \(legacy.count) 个旧键位需重新录制，原绑定将保留。") }
        return lines.joined(separator: "\n")
    }

    private func beginEditing(_ row: ShortcutBinding?, command: BrowserCommand = .commandCenter) {
        action = row?.command.baseCommand ?? command.baseCommand
        targetID = (row?.command ?? command).targetID
        scope = row?.scope ?? .browser
        original = row
        recording = false
        input(row?.keyTitle ?? "")
        editing = true
    }

    private struct Item: Identifiable {
        let command: BrowserCommand
        let binding: ShortcutBinding?
        let title: String
        let changed: Bool
        let unavailable: Bool
        let managed: Bool
        let automatic: Bool
        var id: String {
            let key = ShortcutCatalog.byCommand[command.baseCommand]?.id ?? ""
            return [key, command.targetID ?? "", binding?.keyTitle ?? "", binding?.scope.rawValue ?? ""].joined(separator: ":")
        }
    }

    private var items: [Item] {
        let search = (editing ? text : query).trimmingCharacters(in: .whitespaces)
        let keys = ShortcutNotation.parse(search)
        var result: [Item] = []
        let current = Dictionary(grouping: rows, by: { $0.command.baseCommand })
        let defaults = Dictionary(grouping: ShortcutPreset.defaults, by: \.command)
        let canTag = manualTagsAvailable
        let automatic = store.active.automaticPermanentDeleteShortcuts(occupied: occupied)
        for entry in ShortcutCatalog.entries {
            guard editing || category.isEmpty || category == entry.category else { continue }
            let unsupported = !canTag && entry.command.requiresManualTags
            if unsupported && current[entry.command] == nil { continue }
            var matches = current[entry.command] ?? []
            let changed = matches != (defaults[entry.command] ?? [])
            if entry.command == .permanentDelete { matches += automatic }
            matches += ShortcutPreset.native.filter { $0.command == entry.command }
            if entry.command == .commandCenter && store.active[.systemCommandCenter] == .flag(true) {
                matches.append(.systemCenter)
            }
            if entry.command == .window(.space) {
                for space in context?.spaces?.store.spaces ?? [] {
                    if let key = space.effectiveShortcut, let strokes = ShortcutNotation.parse(key) {
                        matches.append(.init(.window(.space, space.id.uuidString), strokes))
                    }
                }
            }
            var display: [ShortcutBinding?] = matches
            if !editing && !unsupported && !matches.contains(where: { $0.command == entry.command && $0 != .systemCenter }) {
                display.append(nil)
            }
            for row in display {
                let command = row?.command ?? entry.command
                let target = targetName(command)
                let missing = unsupported || command.targetID != nil && target == nil
                let title = entry.command.result(in: nil).title + (target.map { " · " + $0 } ?? (missing ? " · 目标失效" : ""))
                let conflict = row?.keys.contains(where: occupied.contains) == true
                if !editing {
                    if state == "系统冲突" && !conflict { continue }
                    if state == "未绑定" && row != nil || state == "已绑定" && row == nil
                        || state == "已修改" && !changed || state == "目标失效" && !missing { continue }
                }
                if !search.isEmpty && !title.localizedStandardContains(search)
                    && !entry.id.localizedStandardContains(search) && !entry.category.localizedStandardContains(search)
                    && row?.scopeTitle.localizedStandardContains(search) != true {
                    guard let row else { continue }
                    if let keys {
                        guard row.keys.starts(with: keys) || keys.starts(with: row.keys) else { continue }
                    } else if !row.keyTitle.localizedStandardContains(search) { continue }
                }
                let managed = row?.scope == .system || SpaceConfiguration.shortcuts.contains(row?.keyTitle ?? "")
                let needsRecording = row?.needsRecording == true
                let status = needsRecording ? " · 需重新录制" : (conflict ? " · 系统冲突" : "")
                result.append(Item(command: command, binding: row, title: title + status, changed: changed,
                                   unavailable: missing || conflict || needsRecording, managed: managed,
                                   automatic: row.map(automatic.contains) == true))
            }
        }
        return result
    }

    private var bindings: some View {
        let visible = items
        return List(visible) { item in
            Button {
                beginEditing(item.managed || item.automatic ? nil : item.binding, command: item.command)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: item.command.result(in: nil).symbol).frame(width: 20).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1).foregroundStyle(item.unavailable ? Color.orange : Color.primary)
                        if let entry = ShortcutCatalog.byCommand[item.command.baseCommand] {
                            Text(entry.category + (item.changed ? " · 已修改" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let binding = item.binding {
                        Text(ShortcutPreset.native.contains(binding) ? "应用菜单" :
                             item.automatic ? "随删除键位" :
                             item.managed && binding.scope != .system ? "工作空间" : binding.scopeTitle)
                            .font(.caption).foregroundStyle(.secondary)
                        ShortcutKeycaps(row: binding)
                    } else {
                        Text("未绑定").foregroundStyle(.secondary)
                    }
                    Image(systemName: item.managed ? "lock" : "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(item.managed && !ShortcutPreset.native.contains(where: { $0.command == item.command }))
            .help(item.managed ? "请在对应功能中更改此键位" : item.title)
            .accessibilityIdentifier(item.binding.map { "edit-\($0.keyTitle)-\($0.scope.rawValue)" } ?? "bind-\(ShortcutCatalog.byCommand[item.command.baseCommand]!.id)")
            .contextMenu {
                if !item.managed {
                    Button("添加另一组键位") { beginEditing(nil, command: item.command) }
                    Button("恢复此命令默认值") {
                        let defaults = ShortcutPreset.defaults.filter { $0.command == item.command.baseCommand }
                        let remaining = rows.filter { $0.command.baseCommand != item.command.baseCommand }
                        if remaining.contains(where: { row in defaults.contains(where: row.conflicts) }) {
                            failure = "默认键位已被其他命令占用。请先处理冲突。"
                        } else { save(remaining + defaults) }
                    }
                    .disabled(!item.changed)
                }
            }
        }
        .listStyle(.plain)
        .overlay { if visible.isEmpty { Text("没有匹配的命令").foregroundStyle(.secondary) } }
        .clipShape(.rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
    }

    private var edit: some View {
        let options = choices
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("命令", selection: $action) {
                    if action.requiresManualTags && !manualTagsAvailable {
                        Text(action.result(in: nil).title).tag(action).disabled(true)
                    }
                    ForEach(Set(options.map(\.category)).sorted(), id: \.self) { name in
                        Section(name) {
                            ForEach(options.filter { $0.category == name }, id: \.id) { entry in
                                Text(entry.command.result(in: nil).title).tag(entry.command)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("shortcut-command")
                .onChange(of: action) { targetID = nil }
                Picker("焦点", selection: $scope) {
                    Text("浏览器").tag(ShortcutBinding.Scope.browser)
                    Text("文件").tag(ShortcutBinding.Scope.file)
                    Text("文件夹").tag(ShortcutBinding.Scope.directory)
                }
                .frame(width: 158)
                .accessibilityIdentifier("shortcut-scope")
            }
            if case let .window(kind, _) = action, kind.acceptsTarget {
                let choices = targets(for: action)
                Picker("目标", selection: $targetID) {
                    Text("执行时选择").tag(String?.none)
                    if let targetID, !choices.contains(where: { $0.id == targetID }) {
                        Text("目标失效，请重新选择").tag(Optional(targetID))
                    }
                    ForEach(choices) { choice in Text(choice.title).tag(Optional(choice.id)) }
                }.accessibilityIdentifier("shortcut-target")
            }
            HStack {
                TextField("输入键位反查，例如 cmd+k", text: Binding(get: { text }, set: input))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("shortcut-keys")
                Button(recording ? "停止录制" : "录制按键") {
                    if !recording { input("") }
                    recording.toggle()
                }
                .background {
                    if recording {
                        ShortcutRecorder { key in
                            text += (text.isEmpty ? "" : " ") + ShortcutNotation.title(key)
                            if text.split(separator: " ").count >= 4 { recording = false }
                        } finish: { recording = false }
                    }
                }
                Button("清除") { clear() }
                Button(!conflicts.isEmpty && !alreadyAssigned ? "替换冲突键位" : original == nil ? "添加键位" : "更新键位") {
                    guard let draft else { return }
                    save(rows.filter { $0 != original && !draft.conflicts(with: $0) } + [draft])
                }
                .disabled(draft == nil || problem != nil || draft == original || alreadyAssigned)
                .accessibilityIdentifier("apply-shortcut")
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if alreadyAssigned {
                Text("该键位已绑定到所选命令。可选择其他命令或编辑下方键位。").foregroundStyle(.secondary)
            } else if let first = conflicts.first {
                let names = conflicts.count == 1 ? "“\(first.title)”" : "“\(first.title)”等 \(conflicts.count) 个绑定"
                Label("与\(names)冲突，替换会移除冲突键位。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if let original {
                Text("正在编辑“\(original.title)”的 \(original.keyTitle)。清除后可新增其他键位。")
            } else {
                Text("下方按键位反查，包括连续键前缀。可录制最多 4 键，按 Esc 停止。").foregroundStyle(.secondary)
            }
        }
    }

    private func input(_ value: String) {
        text = value
        failure = nil
    }

    private func clear() {
        original = nil
        recording = false
        input("")
    }

    private func save(_ bindings: [ShortcutBinding]) {
        let tables = ShortcutOverrides(rows: bindings)
        perform { try store.update([.shortcuts: .shortcuts(tables)]) }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            editing = false
            query = ""
            clear()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func exchange(export: Bool) async {
        busy = true
        defer { busy = false }
        let profile = store.active
        let url = export ? await BackupFilePanel.destination(named: "Folio macOS.json", type: .json)
                         : await BackupFilePanel.choose()
        guard let url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        perform {
            guard profile == store.active else { throw SettingsError.changedOnDisk }
            if export {
                try store.exportShortcuts(to: url)
            } else {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576 else {
                    throw SettingsError.readFailed
                }
                let archive = try ShortcutArchive(json: Data(contentsOf: url))
                if let key = archive.rows.flatMap(\.keys).first(where: occupied.contains) {
                    throw ShortcutConflict(message: "系统已占用“\(ShortcutNotation.title(key))”，请更改键位后重新导入。")
                }
                importing = archive
            }
        }
    }
}

private struct ShortcutKeycaps: View {
    let row: ShortcutBinding

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                ForEach(row.keys.indices, id: \.self) { index in
                    let stroke = ShortcutNotation.title(row.keys[index])
                    let prefix = stroke.prefix { "⌃⌥⇧⌘".contains($0) }
                    let caps = prefix.map(String.init) + [String(stroke.dropFirst(prefix.count))]
                    HStack(spacing: 3) {
                        ForEach(caps.indices, id: \.self) { i in
                            Text(caps[i]).font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 4).frame(minWidth: 22, minHeight: 21)
                                .background(.background, in: RoundedRectangle(cornerRadius: 5))
                                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.separator) }
                        }
                    }
                }
            }
            .fixedSize()
            Text(row.keyTitle).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.keyTitle)
    }
}
#endif
