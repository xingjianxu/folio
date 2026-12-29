import SwiftUI

struct PointerSettingsButton: View {
    let mappings: PointerMappings
    @State private var presented = false

    var body: some View {
        Button("编辑侧键与轨迹…") { presented = true }
            .accessibilityIdentifier(SettingKey.pointerMappings.rawValue)
            .sheet(isPresented: $presented) {
                PointerSettingsView(profile: SettingsStore.shared.active, mappings: mappings)
            }
    }
}

private struct PointerSettingsView: View {
    let profile: SettingsProfile
    @State var mappings: PointerMappings
    @State private var scope = PointerMappings.Scope()
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("侧键与轨迹").font(.headline)
                Spacer()
                Picker("面板", selection: $scope.panel) {
                    ForEach(PointerMappings.Panel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .frame(width: 176)
                .accessibilityIdentifier("pointer-panel")
                Picker("对象", selection: $scope.object) {
                    ForEach(PointerMappings.Object.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .frame(width: 150)
                .accessibilityIdentifier("pointer-object")
            }
            Text("在文件列表按住 ⌥ 拖动右键，松开执行轨迹。按 Esc 取消。按住 ⌘ 拖动右键可选择拖放操作。")
            Text("触控板可捏合缩放列表或图片，双指旋转预览图。")
            if profile[.pointerGestures] != .flag(true) {
                Label("轨迹已关闭，可在“输入”中启用。侧键始终可用。", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            List(PointerTrigger.allCases, id: \.self) { trigger in
                HStack {
                    Text(trigger.title).font(.headline)
                    Spacer()
                    Picker(trigger.title, selection: $mappings[scope, trigger]) {
                        let fallback = mappings.fallback(for: trigger, in: scope)
                        Text("继承（\(fallback.title)）").tag(nil as PointerMappings.Action?)
                        Divider()
                        ForEach(PointerMappings.Action.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                    .accessibilityIdentifier("pointer-" + trigger.rawValue)
                    .labelsHidden()
                    .frame(width: 260)
                }
                .padding(.vertical, 3)
            }
            .listStyle(.inset)
            Text("优先使用面板和对象都匹配的规则，其次按面板、对象、全部范围依次查找。")
                .font(.callout).foregroundStyle(.secondary)
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            HStack {
                Button("恢复当前范围默认值") {
                    for trigger in PointerTrigger.allCases { mappings[scope, trigger] = nil }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 500)
    }

    private func save() {
        let store = SettingsStore.shared
        guard profile == store.active else {
            failure = "配置方案已更改，请取消后重新打开编辑器。"
            return
        }
        do {
            try store.update([.pointerMappings: .pointerMappings(mappings)])
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
