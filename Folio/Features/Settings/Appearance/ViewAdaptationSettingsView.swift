import SwiftUI

struct ViewAdaptationSettingsView: View {
    let browser: BrowserState
    let directory: BrowserLocation
    let name: String

    @Environment(\.dismiss) private var dismiss
    private let settings = ViewAdaptationSettings.shared
    private let templates = ViewTemplateStore.shared
    @State private var failure: String?
    @State private var managing = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle("全局开启自动适配", isOn: preference(\.enabled))
                        .accessibilityIdentifier("adaptViewsGlobally")
                    Picker("当前目录", selection: preference(\.directories[directory])) {
                        Text("跟随全局").tag(nil as Bool?)
                        Text("开启").tag(true as Bool?)
                        Text("关闭").tag(false as Bool?)
                    }
                    .accessibilityIdentifier("adaptCurrentDirectory")
                } header: {
                    Text("自动适配视图")
                } footer: {
                    Text("当前目录的设置只适用于“\(name)”。手动调整和命名视图优先。")
                }

                Section {
                    ForEach(DirectoryContent.allCases, id: \.self) { content in
                        templatePicker(for: content)
                    }
                } header: {
                    Text("全局模板")
                } footer: {
                    Text("打开目录时按文件类型和项目标志识别。混合内容没有明显多数时保留普通视图。")
                }
            }
            .formStyle(.grouped)
            .disabled(!settings.isReadable)
            Divider()
            HStack {
                Button("管理视图模板…") { managing = true }
                    .accessibilityIdentifier("manageViewTemplates")
                if !settings.isReadable {
                    Text("适配设置无法读取，原有数据已保留。")
                } else if let failure {
                    Text(failure)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("finishViewAdaptation")
            }
            .padding(12)
        }
        .frame(width: 450, height: 418)
        .sheet(isPresented: $managing) {
            ViewTemplateEditor(browser: browser, directory: directory, name: name)
        }
    }

    private func templatePicker(for content: DirectoryContent) -> some View {
        let choice = settings.preferences.choice(for: content)
        let saved = templates.templates
        return Picker(content.title, selection: Binding(
            get: { choice },
            set: { preference(\.choices[content]).wrappedValue = $0 }
        )) {
            ForEach(DirectoryContent.allCases, id: \.self) { preset in
                Text("\(preset.title)列表").tag(ViewAdaptationSettings.Choice.preset(preset))
            }
            Text("图标网格").tag(ViewAdaptationSettings.Choice.grid)
            Text("紧凑排列").tag(ViewAdaptationSettings.Choice.compact)
            if !saved.isEmpty {
                Divider()
                ForEach(saved) { template in
                    Text(verbatim: template.name).tag(ViewAdaptationSettings.Choice.template(template.id))
                }
            }
            if case .template(let id) = choice, !saved.contains(where: { $0.id == id }) {
                Text("模板不可用").tag(choice)
            }
        }
        .accessibilityIdentifier("adaptTemplate." + content.rawValue)
    }

    private func preference<Value>(
        _ key: WritableKeyPath<ViewAdaptationSettings.Preferences, Value>
    ) -> Binding<Value> {
        Binding(get: { settings.preferences[keyPath: key] }, set: { value in
            var next = settings.preferences
            next[keyPath: key] = value
            do {
                try settings.save(next)
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
        })
    }
}
