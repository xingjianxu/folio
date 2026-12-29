import SwiftUI

#if os(macOS)
struct ProfileSettingsView: View {
    let store: SettingsStore
    @Binding var exchange: SettingsHistoryView.Presentation?
    @Binding var failure: String?
    let reset: (SettingGroup) -> Void
    @State private var creating = false
    @State private var name = ""
    @State private var editingJSON = false

    var body: some View {
        Form {
            Section("配置方案") {
                HStack {
                    Picker("当前方案", selection: Binding(
                        get: { store.active.id },
                        set: { id in perform { try store.selectProfile(id) } }
                    )) {
                        ForEach(store.profiles) { profile in
                            Text(verbatim: profile.name).tag(profile.id)
                        }
                    }
                    .accessibilityIdentifier("settings-profile")
                    Button("新建…") {
                        name = ""
                        creating = true
                    }
                }
            }
            .disabled(store.readError != nil)
            Section("历史与交换") {
                LabeledContent("恢复历史版本、导入或导出设置") {
                    Button("历史与交换…") { exchange = .settings }
                }
                .disabled(store.readError != nil)
                if let warning = store.historyWarning {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Section("高级") {
                LabeledContent("从磁盘重新载入设置") {
                    Button("重新载入") { perform { try store.reload() } }
                }
                LabeledContent("配置文件") {
                    Button("编辑 JSON…") { editingJSON = true }.disabled(store.readError != nil)
                }
                LabeledContent("按原分组恢复默认值") {
                    Menu("选择分组…") {
                        ForEach(SettingGroup.allCases, id: \.self) { group in
                            Button(group.rawValue) { reset(group) }
                                .disabled(!store.active.overrides.keys.contains { $0.definition.group == group })
                        }
                    }
                    .fixedSize()
                    .disabled(store.readError != nil || store.active.overrides.isEmpty)
                    .accessibilityIdentifier("settings-reset-group")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $editingJSON) { SettingsJSONEditor(store: store) }
        .alert("新建配置方案", isPresented: $creating) {
            TextField("方案名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("创建") {
                perform { try store.createProfile(name: name) }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("新方案从默认设置开始，创建后立即切换。")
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
#endif
