import SwiftUI

struct IndexExclusionsSection: View {
    let snapshot: FolioIndexSettingsSnapshot
    let editable: Bool
    let apply: (LocalIndexSettings.Change, FolioSourceKey) -> Void
    let confirm: (String, String, String, LocalIndexSettings.Change, FolioSourceKey, Bool) -> Void

    @State private var kind = Kind.name
    @State private var input = ""
    @State private var scope: Data?

    var body: some View {
        Section("排除规则") {
            ForEach(snapshot.exclusions, id: \.self) { exclusion in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label(for: exclusion))
                        Text(scopeName(exclusion.hasScopePath ? exclusion.scopePath : nil))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("移除规则…") {
                        confirm(
                            "移除此排除规则？", "移除规则",
                            "\(label(for: exclusion))\n\(scopeName(exclusion.hasScopePath ? exclusion.scopePath : nil))\n\n匹配的项目将按目录原有等级索引，包括已启用的全文范围。",
                            .removeExclusion(exclusion), snapshot.source, false
                        )
                    }
                }
            }
            Picker("作用范围", selection: $scope) {
                Text("所有索引目录").tag(nil as Data?)
                ForEach(snapshot.scopes, id: \.path) { scope in
                    Text(scopeName(scope.path)).tag(Optional(scope.path))
                }
            }
            Picker("排除条件", selection: $kind) {
                Text("同名文件或文件夹").tag(Kind.name)
                Text("指定路径").tag(Kind.path)
            }
            TextField(kind == .name ? "完整名称" : "绝对路径", text: $input)
                .accessibilityIdentifier("index-settings-exclusion")
            Button("添加排除规则") {
                var exclusion = FolioIndexSettingsExclusion()
                if let scope { exclusion.scopePath = scope }
                switch kind {
                case .name: exclusion.name = Data(input.utf8)
                case .path: exclusion.path = Data(input.utf8)
                }
                apply(.addExclusion(exclusion), snapshot.source)
            }
            .disabled(!validRule)
        }
        .disabled(!editable)
        .onChange(of: snapshot.scopes.map(\.path)) { _, paths in
            if let scope, !paths.contains(scope) { self.scope = nil }
        }
        .onChange(of: snapshot.exclusions) { _, exclusions in
            guard exclusions.contains(where: matchesDraft) else { return }
            input = ""
        }
    }

    private enum Kind {
        case name, path
    }

    private var validRule: Bool {
        guard !input.isEmpty, !input.utf8.contains(0) else { return false }
        switch kind {
        case .name: return !input.contains("/") && input != "." && input != ".."
        case .path: return input.hasPrefix("/")
        }
    }

    private func matchesDraft(_ exclusion: FolioIndexSettingsExclusion) -> Bool {
        let exclusionScope = exclusion.hasScopePath ? exclusion.scopePath : nil
        guard exclusionScope == scope else { return false }
        let bytes = Data(input.utf8)
        switch kind {
        case .name: return exclusion.rule == .name(bytes)
        case .path: return exclusion.rule == .path(bytes)
        }
    }

    private func label(for exclusion: FolioIndexSettingsExclusion) -> String {
        switch exclusion.rule {
        case let .path(path): "路径 · \(String(decoding: path, as: UTF8.self))"
        case let .name(name): "名称 · \(String(decoding: name, as: UTF8.self))"
        case nil: "未知规则"
        }
    }

    private func scopeName(_ path: Data?) -> String {
        path.map { String(decoding: $0, as: UTF8.self) } ?? "所有索引目录"
    }
}
