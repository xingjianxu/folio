import SwiftUI

struct SpaceEditor: View {
    let spaces: SpaceSwitcher
    let original: SpaceConfiguration?
    @State var draft: SpaceConfiguration
    @State private var removing = false
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let problem = spaces.problem(draft, editing: original)
        VStack(alignment: .leading, spacing: 16) {
            Label(original == nil ? "新建工作空间" : "编辑工作空间", systemImage: draft.icon)
                .font(.headline)
                .foregroundStyle(draft.tint)
            Form {
                TextField("名称", text: $draft.name)
                    .focusedValue(\.browserCommandFocus, .text)
                    .accessibilityIdentifier("spaceName")
                Picker("图标", selection: $draft.icon) {
                    Label("工作空间", systemImage: "square.stack.3d.up").tag("square.stack.3d.up")
                    Label("项目", systemImage: "briefcase").tag("briefcase")
                    Label("书籍", systemImage: "book").tag("book")
                    Label("照片", systemImage: "photo").tag("photo")
                    Label("归档", systemImage: "archivebox").tag("archivebox")
                }
                Picker("颜色", selection: $draft.color) {
                    ForEach(SpaceConfiguration.colors, id: \.key) { color in
                        Text(color.name).tag(color.key)
                    }
                }
                Picker("快捷键", selection: $draft.effectiveShortcut) {
                    Text("无").tag(String?.none)
                    ForEach(SpaceConfiguration.shortcuts, id: \.self) { shortcut in
                        Text(shortcut).tag(Optional(shortcut))
                    }
                }
                .accessibilityIdentifier("spaceShortcut")
                Picker("默认选择模式", selection: $draft.defaultSelection) {
                    ForEach(BrowserSelectionMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("spaceSelectionMode")
                Picker("收藏夹", selection: $draft.favoriteScope) {
                    Text("全局和当前空间").tag(SpaceConfiguration.FavoriteScope.combined)
                    Text("仅全局").tag(SpaceConfiguration.FavoriteScope.global)
                    Text("仅当前空间").tag(SpaceConfiguration.FavoriteScope.space)
                }
            }
            if let problem, !draft.name.isEmpty || original != nil {
                Text(problem).foregroundStyle(.secondary)
            } else if failed {
                Text("更改失败，请检查窗口配置能否写入。").foregroundStyle(.red)
            }
            HStack {
                if let original, !original.isPinned, spaces.store.spaces.count > 1 {
                    Button("删除空间…", role: .destructive) { removing = true }
                        .disabled(!spaces.store.spaces.contains(original))
                        .alert("删除“\(original.name)”？", isPresented: $removing) {
                            Button("取消", role: .cancel) {}
                            Button("删除", role: .destructive) {
                                guard spaces.store.spaces.contains(original) else { return }
                                commit { try spaces.store.removeSpace(original.id) }
                            }
                        } message: {
                            Text("所有窗口都会移除此空间及其浏览现场。文件和后台任务将保留。")
                        }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "创建并切换" : "保存") {
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    commit {
                        if original == nil {
                            try spaces.store.addSpace(draft, activatingIn: spaces.session)
                        } else {
                            try spaces.store.updateSpace(draft)
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
                .accessibilityIdentifier("saveSpace")
            }
        }
        .frame(width: 320)
        .padding(20)
    }

    private func commit(_ change: () throws -> Void) {
        do {
            try change()
            dismiss()
        } catch {
            failed = true
        }
    }
}
