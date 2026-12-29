import SwiftUI

struct VisibilitySettingsButton: View {
    let layers: [VisibilityLayer]
    @State private var presented = false

    var body: some View {
        Button("编辑隐藏规则…") { presented = true }
            .accessibilityIdentifier("rules.visibility")
            .sheet(isPresented: $presented) {
                VisibilitySettingsEditor(profile: SettingsStore.shared.active,
                                         layers: layers.isEmpty ? [VisibilityLayer()] : layers)
            }
    }
}

private struct VisibilitySettingsEditor: View {
    let profile: SettingsProfile
    @State var layers: [VisibilityLayer]
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    private var spaces: [SpaceConfiguration] { WindowSessionStore.shared?.spaces ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("分层隐藏规则").font(.headline)
            Text("规则依次应用于全局、工作空间和目录（含子目录）。\n覆盖上级时忽略继承的规则和 .gitignore 设置，仍隐藏系统项。")
                .multilineTextAlignment(.leading)
                .foregroundStyle(.secondary)
            Form {
                ForEach(layers.indices, id: \.self) { index in
                    Section {
                        layerEditor($layers[index], index: index)
                    }
                }
            }
            .formStyle(.grouped)
            if let message = VisibilityLayer.problem(in: layers) ?? failure {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            HStack {
                Menu("添加范围") {
                    Button("全局") { layers.append(VisibilityLayer()) }
                        .disabled(layers.contains { $0.scope == .global })
                    Menu("工作空间") {
                        ForEach(spaces) { space in
                            Button(space.name) {
                                layers.append(VisibilityLayer(scope: .space, target: space.id.uuidString))
                            }
                            .disabled(layers.contains { $0.target == space.id.uuidString })
                        }
                    }
                    Button("目录") { layers.append(VisibilityLayer(scope: .directory)) }
                }
                .fixedSize()
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(VisibilityLayer.problem(in: layers) != nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 480)
    }

    @ViewBuilder
    private func layerEditor(_ layer: Binding<VisibilityLayer>, index: Int) -> some View {
        HStack {
            switch layer.wrappedValue.scope {
            case .global: Text("全局").fontWeight(.medium)
            case .space:
                let space = spaces.first { $0.id.uuidString == layer.wrappedValue.target }
                Text("空间 · \(space?.name ?? "不可用")").fontWeight(.medium)
            case .directory:
                TextField("目录", text: layer.target, prompt: Text("目录的绝对路径"))
                    .textFieldStyle(.roundedBorder)
            }
            Spacer()
            if layer.wrappedValue.scope != .global {
                Toggle("覆盖上级", isOn: layer.replace).toggleStyle(.checkbox).fixedSize()
            }
            Button("移除范围") { layers.remove(at: index) }
                .buttonStyle(.borderless)
        }
        ForEach(layer.wrappedValue.rules.indices, id: \.self) { index in
            ruleEditor(layer.rules[index]) { layer.wrappedValue.rules.remove(at: index) }
        }
        Button("添加规则", systemImage: "plus") { layer.wrappedValue.rules.append(VisibilityRule()) }
    }

    private func ruleEditor(_ rule: Binding<VisibilityRule>, remove: @escaping () -> Void) -> some View {
        HStack {
            Toggle("启用规则", isOn: rule.enabled).labelsHidden()
            Picker("匹配方式", selection: rule.kind) {
                ForEach(VisibilityRule.Kind.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
            }
            .labelsHidden()
            .frame(width: 120)
            .accessibilityIdentifier("visibility-kind")
            TextField("规则内容", text: rule.pattern, prompt: Text(rule.wrappedValue.kind.hint))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityIdentifier("visibility-pattern")
            Button("移除规则", systemImage: "minus.circle", action: remove)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }

    private func save() {
        let store = SettingsStore.shared
        guard profile == store.active else {
            failure = "配置方案已更改，请取消后重新打开编辑器。"
            return
        }
        do {
            try store.update([.visibility: .visibility(layers.filter { $0.replace || !$0.rules.isEmpty })])
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
