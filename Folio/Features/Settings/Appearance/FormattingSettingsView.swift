import SwiftUI

struct FormattingSettingsButton: View {
    let rules: [FormattingRule]
    @State private var presented = false

    var body: some View {
        Button("编辑格式规则…") { presented = true }
            .accessibilityIdentifier("rules.formatting")
            .sheet(isPresented: $presented) {
                FormattingEditor(profile: SettingsStore.shared.active, rules: rules.isEmpty ? [.init()] : rules)
            }
    }
}

private struct FormattingEditor: View {
    let profile: SettingsProfile
    @State var rules: [FormattingRule]
    @State private var selection = 0
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("列表条件格式").font(.headline)
                Spacer()
                if !rules.isEmpty {
                    Picker("规则", selection: $selection) {
                        ForEach(rules.indices, id: \.self) { index in
                            let rule = rules[index]
                            let title = rule.conditions.map {
                                $0.value.isEmpty ? $0.kind.title : $0.kind.title + " " + $0.value
                            }.joined(separator: "、")
                            Text("\(index + 1) · \(title)").tag(index)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 215)
                    .accessibilityIdentifier("format-rule")
                    Button("删除规则", systemImage: "minus") {
                        rules.remove(at: selection)
                        selection = max(0, selection - 1)
                    }
                }
                Button("添加规则", systemImage: "plus") {
                    rules.append(FormattingRule())
                    selection = rules.count - 1
                }
                .disabled(rules.count >= 64)
            }
            Text("满足全部条件时生效。优先级越高，越优先使用该样式；同级以靠后的规则为准。")
                .foregroundStyle(.secondary)
            if rules.indices.contains(selection) {
                FormattingRuleForm(rule: $rules[selection]).id(selection)
            } else {
                ContentUnavailableView("尚无规则", systemImage: "paintbrush")
            }
            if let message = FormattingRule.problem(in: rules) ?? failure {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            HStack {
                if profile[.formattingEnabled] != .flag(true) {
                    Text("请在“显示规则”中打开“启用列表条件格式”。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(FormattingRule.problem(in: rules) != nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 544)
    }

    private func save() {
        let store = SettingsStore.shared
        guard profile == store.active else {
            failure = "配置方案已更改，请取消后重新打开编辑器。"
            return
        }
        do {
            try store.update([.formatting: .formatting(rules)])
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct FormattingRuleForm: View {
    @Binding var rule: FormattingRule
    private var spaces: [SpaceConfiguration] { WindowSessionStore.shared?.spaces ?? [] }

    var body: some View {
        Form {
            Section {
                HStack {
                    Toggle("启用此规则", isOn: $rule.enabled)
                    Spacer()
                    Stepper("优先级 \(rule.priority)", value: $rule.priority, in: 0...999)
                }
                Picker("范围", selection: Binding(
                    get: { rule.scope },
                    set: { scope in
                        rule.scope = scope
                        rule.target = scope == .space ? spaces.first?.id.uuidString ?? "" : ""
                    }
                )) {
                    Text("全局").tag(VisibilityLayer.Scope.global)
                    Text("工作空间").tag(VisibilityLayer.Scope.space).disabled(spaces.isEmpty)
                    Text("目录及子目录").tag(VisibilityLayer.Scope.directory)
                }
                if rule.scope == .space {
                    Picker("工作空间", selection: $rule.target) {
                        ForEach(spaces) { Text($0.name).tag($0.id.uuidString) }
                        if !spaces.contains(where: { $0.id.uuidString == rule.target }) {
                            Text("不可用").tag(rule.target)
                        }
                    }
                } else if rule.scope == .directory {
                    TextField("目录绝对路径", text: $rule.target)
                }
            }
            Section {
                ForEach(rule.conditions.indices, id: \.self) { index in
                    HStack {
                        Picker("条件", selection: Binding(
                            get: { rule.conditions[index].kind },
                            set: { rule.conditions[index] = .init(kind: $0) }
                        )) {
                            ForEach(FormattingRule.Condition.Kind.allCases, id: \.self) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        .frame(width: 210)
                        .accessibilityIdentifier("format-condition-\(index)")
                        if rule.conditions[index].kind.takesValue {
                            TextField("条件值", text: $rule.conditions[index].value)
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("format-value-\(index)")
                        }
                        Spacer()
                        Button("移除条件", systemImage: "minus.circle") { rule.conditions.remove(at: index) }
                            .labelStyle(.iconOnly)
                            .disabled(rule.conditions.count == 1)
                    }
                }
                Button("添加条件", systemImage: "plus") { rule.conditions.append(.init()) }
                    .disabled(rule.conditions.count >= 12)
            } footer: {
                Text("空目录依据已完成的目录统计或空目录列表判断。Git 状态仅适用于本机文件夹。")
            }
            Section {
                HStack {
                    Text("样式模板")
                    Spacer()
                    Button("重点") { rule.style = .emphasis }
                    Button("项目文件夹") { rule.style = .project }
                    Button("淡化") { rule.style = .muted }
                    Button("清空样式") { rule.style = .init() }
                }
                HStack {
                    tint("名称", $rule.style.name)
                    tint("背景", $rule.style.background)
                    tint("类型", $rule.style.kind)
                }
                HStack {
                    tint("大小", $rule.style.size)
                    tint("修改时间", $rule.style.modified)
                    tint("属性", $rule.style.attributes)
                }
                HStack {
                    Picker("名称字形", selection: $rule.style.face) {
                        Text("沿用").tag(nil as RowStyle.Face?)
                        Text("粗体").tag(RowStyle.Face.bold)
                        Text("斜体").tag(RowStyle.Face.italic)
                        Text("等宽").tag(RowStyle.Face.monospaced)
                    }
                    Picker("不透明度", selection: $rule.style.opacity) {
                        Text("沿用").tag(nil as RowStyle.Opacity?)
                        Text("100%").tag(RowStyle.Opacity.full)
                        Text("90%").tag(RowStyle.Opacity.medium)
                        Text("75%").tag(RowStyle.Opacity.reduced)
                    }
                }
                HStack {
                    Picker("角标", selection: $rule.style.badge) {
                        Text("沿用").tag(nil as RowStyle.Badge?)
                        Text("星标").tag(RowStyle.Badge.star)
                        Text("喜爱").tag(RowStyle.Badge.heart)
                        Text("旗标").tag(RowStyle.Badge.flag)
                    }
                    Picker("文件夹图标", selection: $rule.style.folder) {
                        Text("沿用").tag(nil as RowStyle.Folder?)
                        Text("实心").tag(RowStyle.Folder.filled)
                        Text("共享").tag(RowStyle.Folder.shared)
                        Text("圆形").tag(RowStyle.Folder.circled)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func tint(_ label: String, _ selection: Binding<RowStyle.Tint?>) -> some View {
        Picker(label, selection: selection) {
            Text("沿用").tag(nil as RowStyle.Tint?)
            ForEach(RowStyle.Tint.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}
