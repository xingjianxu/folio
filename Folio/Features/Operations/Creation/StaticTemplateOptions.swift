import SwiftUI

struct StaticTemplateOptions: View {
    @Bindable var edit: BrowserNameEdit
    private let store = StaticTemplateStore.shared

    var body: some View {
        let saved = store.templates.filter { $0.supports(edit.command, in: edit.location) }
        let candidate = edit.templateCandidate
        let selected = edit.draft.template
        if !saved.isEmpty || selected != nil {
            HStack {
                Picker("静态模板", selection: Binding(
                    get: { selected?.id },
                    set: { id in edit.draft.template = saved.first { $0.id == id } }
                )) {
                    Text("空白").tag(UUID?.none)
                    ForEach(saved) { template in
                        let duplicate = saved.contains { $0.id != template.id && $0.name == template.name }
                        Text(duplicate ? template.path : template.name).tag(Optional(template.id))
                    }
                }
                .accessibilityIdentifier("staticTemplates")
                if let selected {
                    Button("移除引用") {
                        store.remove(selected)
                        edit.draft.template = nil
                    }
                    .accessibilityIdentifier("removeTemplate")
                    .help("仅从模板库移除，保留原件")
                }
            }
        }
        if let selected {
            Text(selected.path)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
                .help(selected.path)
                .accessibilityIdentifier("templateSource")
        } else if let candidate, candidate.supports(edit.command, in: edit.location),
                  !saved.contains(where: { $0.source == candidate.source }) {
            Button {
                store.save(candidate)
                edit.draft.template = candidate
            } label: {
                Label("将「\(candidate.name)」存为模板", systemImage: "plus")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help("保存原件引用，新建时复制原件内容")
            .accessibilityIdentifier("saveTemplate")
        }
    }
}
