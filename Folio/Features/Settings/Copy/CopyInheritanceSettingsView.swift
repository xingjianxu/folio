import SwiftUI

struct CopyInheritanceSettingsView: View {
    @State private var model = CopyInheritanceSettingsModel()

    var body: some View {
        Form {
            Section {
                if let policy = model.settings?.policy {
                    Group {
                        preference("标签", id: "tags", enabled: policy.tags, change: { .tags($0) })
                        preference("评分", id: "rating", enabled: policy.rating, change: { .rating($0) })
                        preference("备注", id: "notes", enabled: policy.notes, change: { .notes($0) })
                        preference("全局自定义属性", id: "global-attributes",
                                   enabled: policy.globalAttributes, change: { .globalAttributes($0) })
                    }
                    .disabled(!model.canEdit)
                }
                if model.isLoading {
                    ProgressView("正在读取复制设置…")
                } else if model.isSaving {
                    ProgressView("正在保存复制设置…")
                }
                if let message = model.errorMessage ?? model.availabilityMessage {
                    Label(message, systemImage: "exclamationmark.circle")
                    if model.canReload {
                        Button("重新读取") { Task { await model.reload() } }
                    }
                }
            } header: {
                Text("复制时继承")
            } footer: {
                Text("更改适用于随后开始复制的任务。每个副本始终拥有新的 Folio ID。")
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("copy-inheritance-settings")
        .task { await model.reload() }
    }

    private func preference(
        _ label: String, id: String, enabled: Bool,
        change: @escaping (Bool) -> LocalCopyInheritanceSettings.Change
    ) -> some View {
        Toggle(label, isOn: Binding(
            get: { enabled },
            set: { value in
                Task { await model.update(change(value)) }
            }
        ))
        .accessibilityIdentifier("copy-inheritance-" + id)
    }
}
