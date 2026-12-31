import SwiftUI

struct SettingsJSONEditor: View {
    let store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var original: SettingsDocument?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("编辑全部配置方案").font(.headline)
            Text("values 只保存已改项。移除字段即可恢复默认值。请勿填写密码或密钥。")
                .foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .accessibilityIdentifier("settings-json")
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: apply)
                    .keyboardShortcut(.defaultAction)
                    .disabled(original == nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 440)
        .onAppear {
            do {
                draft = String(decoding: try store.document.json(), as: UTF8.self)
                original = store.document
            } catch {
                failure = "无法生成设置 JSON。"
            }
        }
    }

    private func apply() {
        guard store.document == original else {
            failure = SettingsError.changedProfile.localizedDescription
            return
        }
        do {
            try store.applyJSON(Data(draft.utf8))
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
