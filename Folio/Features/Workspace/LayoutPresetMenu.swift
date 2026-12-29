import SwiftUI

struct LayoutPresetMenu: View {
    let layout: PaneLayout
    @Binding var saving: Bool
    @Binding var removing: LayoutPreset?

    var body: some View {
        Menu("布局预设") {
            ForEach(LayoutPreset.BuiltIn.allCases, id: \.self) { choice in
                Button(choice.rawValue) { choice.preset.apply(to: layout) }
            }
            if let store = LayoutPresetStore.shared {
                Divider()
                ForEach(store.presets) { preset in
                    Button(preset.title) { preset.apply(to: layout) }
                }
                Divider()
                Button("保存当前布局…") { saving = true }
                if !store.presets.isEmpty {
                    Menu("删除预设") {
                        ForEach(store.presets) { preset in
                            Button(preset.name + "…") { removing = preset }
                        }
                    }
                }
            } else if layout.activePane.browser.isLive {
                Text("无法读取自定义布局")
            }
        }
    }
}

private extension LayoutPreset {
    var title: String {
        switch (includesTabs, includesLocations) {
        case (false, false): name
        case (true, false): name + " · 含标签"
        case (false, true): name + " · 含目录"
        case (true, true): name + " · 含标签和目录"
        }
    }
}

struct LayoutPresetEditor: View {
    let layout: PaneLayout
    let store: LayoutPresetStore
    @State private var name = ""
    @State private var tabs = false
    @State private var locations = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("保存当前布局", systemImage: "rectangle.split.2x1").font(.headline)
            TextField("预设名称", text: $name)
                .focusedValue(\.browserCommandFocus, .text)
                .accessibilityIdentifier("layoutPresetName")
            Toggle("包含位置标签页", isOn: $tabs)
                .accessibilityIdentifier("layoutPresetTabs")
            Toggle("包含目录位置", isOn: $locations)
                .accessibilityIdentifier("layoutPresetLocations")
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !name.isEmpty && !store.accepts(name) {
                Text("请输入未使用的预设名称。").foregroundStyle(.secondary)
            } else if let failure {
                Text(failure).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!store.accepts(name))
                    .accessibilityIdentifier("saveLayoutPreset")
            }
        }
        .frame(width: 320, alignment: .leading)
        .padding(20)
    }

    private var detail: String {
        let scope = "可在任意空间的当前任务标签中应用。"
        switch (tabs, locations) {
        case (false, false): return scope + "仅调整面板布局，保留现有目录。"
        case (true, false): return scope + "恢复标签数量、固定和分组，保留现有目录。"
        case (false, true): return scope + "恢复各栏当前目录，保留栏内其他标签。"
        case (true, true): return scope + "用保存的位置标签和目录替换当前任务中的位置标签。"
        }
    }

    private func save() {
        do {
            try store.add(LayoutPreset(name: name, layout: layout, includesTabs: tabs, includesLocations: locations))
            dismiss()
        } catch LayoutPreset.Failure.unavailableLocation {
            failure = "有目录尚未加载，请检查位置后重试。"
        } catch {
            failure = "无法保存预设，请检查配置目录是否可写。"
        }
    }
}

struct LayoutPresetPresentation: ViewModifier {
    let layout: PaneLayout
    let spaces: SpaceSwitcher?
    @Binding var savingLayout: Bool
    @Binding var removingLayout: LayoutPreset?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $savingLayout) {
                if let store = LayoutPresetStore.shared {
                    LayoutPresetEditor(layout: layout, store: store)
                }
            }
            .alert("删除布局预设“\(removingLayout?.name ?? "")”？", isPresented: Binding(
                get: { removingLayout != nil }, set: { if !$0 { removingLayout = nil } }
            ), presenting: removingLayout) { preset in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    do { try LayoutPresetStore.shared?.remove(preset.id) }
                    catch { spaces?.failure = "无法删除布局预设，请检查配置目录是否可写。" }
                }
            }
    }
}
