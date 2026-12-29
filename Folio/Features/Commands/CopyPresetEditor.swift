import SwiftUI

struct CopyPresetEditor: View {
    let store: CopyPresetStore
    let sample: CopyAsSelection
    let close: () -> Void
    @State private var draft = CopyPreset()

    var body: some View {
        let editing = store.presets.contains { $0.id == draft.id }
        let problem = store.problem(draft)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("复制格式预设").font(.headline)
                Spacer()
                if !store.presets.isEmpty {
                    Menu(editing ? "切换预设" : "编辑已有预设") {
                        Button("新建预设") { draft = CopyPreset() }
                        Divider()
                        ForEach(store.presets) { preset in
                            Button(preset.name) { draft = preset }
                        }
                    }
                    .fixedSize()
                }
            }
            TextField("预设名称", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("copyPresetName")
            HStack {
                Text("每项格式")
                Spacer()
                Menu("追加占位符") {
                    ForEach(CopyTemplate.Field.choices, id: \.key) { choice in
                        Button("\(choice.field.title)  {{\(choice.key)}}") {
                            draft.template += "{{\(choice.key)}}"
                        }
                    }
                }
                .fixedSize()
            }
            TextField("{{name}}", text: $draft.template)
                .font(.body.monospaced())
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("copyPresetTemplate")
            Picker("列表格式", selection: $draft.format) {
                ForEach(CopyListFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            .fixedSize()
            Group {
                if let problem, !draft.name.isEmpty || (try? CopyTemplate(draft.template)) == nil {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .accessibilityIdentifier("copyPresetProblem")
                } else if let preview = draft.text(in: sample) {
                    Text("首项预览\n\(preview)")
                        .foregroundStyle(.secondary)
                } else {
                    Text("所选项目缺少原生路径，此预设当前不可用。")
                }
            }
            .lineLimit(4)
            .frame(height: 70, alignment: .topLeading)
            HStack {
                if editing {
                    Button("删除预设", role: .destructive) {
                        store.remove(draft.id)
                        close()
                    }
                }
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("保存预设") {
                    store.save(draft)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .frame(width: 420)
        .padding(20)
    }
}
