import SwiftUI
import UniformTypeIdentifiers

struct ViewTemplateEditor: View {
    let browser: BrowserState
    let directory: BrowserLocation
    let name: String

    @Environment(\.dismiss) private var dismiss
    private let templates = ViewTemplateStore.shared
    @State private var draft = ""
    @State private var fields: Set<FileViewOverrides.Field> = [.kind, .columns, .sort, .group]
    @State private var selectedID: UUID?
    @State private var removing: FileViewTemplate?
    @State private var failure: String?
    @State private var busy = false

    var body: some View {
        let stored = templates.templates
        let selected = stored.first { $0.id == selectedID }
        let current = browser.adaptableDirectory?.location == directory && browser.requestID == nil
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack {
                        TextField("模板名称", text: $draft)
                            .accessibilityIdentifier("viewTemplateName")
                        Button("创建模板") {
                            perform {
                                let template = FileViewTemplate(name: draft, fields: .capture(fields, from: browser.viewConfiguration))
                                selectedID = try templates.save(template).id
                                draft = ""
                            }
                        }
                        .disabled(!current || !browser.canSaveView || fields.isEmpty ||
                                  draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("createViewTemplate")
                    }
                    HStack {
                        ForEach(FileViewOverrides.Field.allCases, id: \.self) { field in
                            Toggle(field.rawValue, isOn: Binding(
                                get: { fields.contains(field) },
                                set: { if $0 { fields.insert(field) } else { fields.remove(field) } }
                            ))
                            .accessibilityIdentifier("viewTemplateField." + field.rawValue)
                        }
                    }
                    .toggleStyle(.checkbox)
                } header: {
                    Text("从当前视图创建")
                } footer: {
                    Text("标准列记录大小、类型、访问时间和修改时间的显隐。筛选包含输入的文字。")
                }
                Section("已存模板") {
                    Picker("模板", selection: $selectedID) {
                        Text("选择模板").tag(nil as UUID?)
                        ForEach(stored) { template in
                            Text(verbatim: template.name).tag(Optional(template.id))
                        }
                    }
                    .accessibilityIdentifier("viewTemplateSelection")
                    HStack {
                        Button("导入…") { Task { await exchange(nil) } }
                        Button("导出…") { Task { await exchange(selected) } }
                            .disabled(selected == nil)
                        Spacer()
                        Button("删除模板…", role: .destructive) { removing = selected }
                            .disabled(selected == nil)
                    }
                }
                bindingSection(selected: selected, rule: templates.rule(for: directory))
                    .disabled(!current)
            }
            .formStyle(.grouped)
            .disabled(!templates.isReadable || busy)
            Divider()
            HStack {
                if !templates.isReadable {
                    Text("视图模板无法读取，原有数据已保留。")
                } else if let failure {
                    Text(failure).foregroundStyle(.red)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .disabled(busy)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("finishViewTemplates")
            }
            .padding(12)
        }
        .frame(width: 510, height: 560)
        .onAppear { selectedID = templates.boundTemplate(for: directory)?.id }
        .alert("删除视图模板？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { template in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                perform {
                    try templates.remove(template.id)
                    selectedID = nil
                }
            }
        } message: { template in
            Text("删除“\(template.name)”会解除各目录对它的绑定，原有文件不受影响。")
        }
    }

    private func bindingSection(selected: FileViewTemplate?, rule: DirectoryViewRule) -> some View {
        Section {
            if let bound = templates.boundTemplate(for: directory) {
                LabeledContent(bound.id == rule.templateID ? "已绑定" : "继承自上级", value: bound.name)
            } else {
                Text("未绑定模板").foregroundStyle(.secondary)
            }
            HStack {
                Button("绑定到此目录及子目录") {
                    guard let selected else { return }
                    perform {
                        var next = templates.rule(for: directory)
                        next.templateID = selected.id
                        try templates.saveRule(next, for: directory)
                    }
                }
                .disabled(selected == nil || selected?.id == rule.templateID)
                .accessibilityIdentifier("bindViewTemplate")
                Spacer()
                Button("清除本目录规则") {
                    perform { try templates.saveRule(DirectoryViewRule(), for: directory) }
                }
                .disabled(rule == DirectoryViewRule())
                .accessibilityIdentifier("clearViewTemplateRule")
            }
        } header: {
            Text("目录规则 · \(name)").lineLimit(1)
        } footer: {
            if ViewAdaptationSettings.shared.preferences.directories[directory] == false {
                Text("本目录已关闭适配，子目录仍可继承。")
            } else {
                Text("手动调整与命名视图优先。清除后恢复继承上级设置。")
            }
        }
    }

    private func exchange(_ exporting: FileViewTemplate?) async {
        busy = true
        defer { busy = false }
        let url: URL?
        if let exporting {
            url = await BackupFilePanel.destination(named: exporting.name + ".json", type: .json)
        } else {
            url = await BackupFilePanel.choose(prompt: "导入视图模板")
        }
        guard let url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        perform {
            if let exporting {
                try templates.exportTemplate(exporting.id).write(to: url, options: .atomic)
            } else {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, let size = info.fileSize else { throw ViewTemplateStore.Problem.invalid }
                guard size <= ViewTemplateStore.maximumFileSize else { throw ViewTemplateStore.Problem.tooLarge }
                selectedID = try templates.importTemplate(Data(contentsOf: url)).id
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}
