import SwiftUI

struct ContextMenuSettingsButton: View {
    let settings: ContextMenuSettings
    @State private var presented = false

    var body: some View {
        Button("编辑右键菜单…") { presented = true }
            .accessibilityIdentifier(SettingKey.contextMenus.rawValue)
            .sheet(isPresented: $presented) {
                ContextMenuEditor(profile: SettingsStore.shared.active, settings: settings)
            }
    }
}

private struct ContextMenuEditor: View {
    let profile: SettingsProfile
    @State var settings: ContextMenuSettings
    @State private var scope = MenuScope.file
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("右键菜单").font(.headline)
                Picker("对象", selection: $scope) {
                    ForEach(MenuScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .frame(width: 180)
                .accessibilityIdentifier("menu-scope")
                Spacer()
                if scope.supportsServices {
                    Toggle("系统服务", isOn: $settings[scope].services)
                        .help("让 macOS 根据可读取的本机文件提供服务")
                }
            }
            Text("子菜单出现在第一个可见成员的位置。仅可用时显示的操作会在不可执行时隐藏。")
                .font(.callout).foregroundStyle(.secondary)
            List {
                ForEach($settings[scope].rows) { $row in
                    editorRow($row)
                }
            }
            .listStyle(.inset)
            .id(scope)
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            HStack {
                Button("恢复此菜单默认值") { settings[scope] = ContextMenuLayout(scope) }
                    .disabled(settings.overrides[scope] == nil)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 500)
    }

    private func editorRow(_ row: Binding<ContextMenuLayout.Row>) -> some View {
        let action = row.wrappedValue.action
        let rows = settings[scope].rows
        return HStack {
            Text(action.title)
                .foregroundStyle(row.wrappedValue.display == .hidden ? .secondary : .primary)
            if action == .copyName && scope != .path {
                Text("⌥ 完整路径").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("层级", selection: row.group) {
                ForEach(ContextMenuLayout.Group.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 110)
            .accessibilityIdentifier("menu-group-" + action.rawValue)
            Picker("显示条件", selection: row.display) {
                ForEach(ContextMenuLayout.Display.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 135)
            .accessibilityIdentifier("menu-display-" + action.rawValue)
            Button("上移", systemImage: "chevron.up") { move(action, by: -1) }
                .disabled(rows.first?.action == action)
                .accessibilityIdentifier("menu-up-" + action.rawValue)
            Button("下移", systemImage: "chevron.down") { move(action, by: 1) }
                .disabled(rows.last?.action == action)
                .accessibilityIdentifier("menu-down-" + action.rawValue)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
    }

    private func move(_ action: ContextAction, by delta: Int) {
        let rows = settings[scope].rows
        guard let index = rows.firstIndex(where: { $0.action == action }),
              rows.indices.contains(index + delta) else { return }
        settings[scope].rows.swapAt(index, index + delta)
    }

    private func save() {
        let store = SettingsStore.shared
        guard profile == store.active else {
            failure = "配置方案已更改，请取消后重新打开编辑器。"
            return
        }
        do {
            try store.update([.contextMenus: .contextMenus(settings)])
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
