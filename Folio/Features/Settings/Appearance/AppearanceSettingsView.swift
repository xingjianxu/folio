import SwiftUI

#if os(macOS)
struct AppearanceSettingsView: View {
    let target: SettingKey?
    @Binding var exchange: SettingsHistoryView.Presentation?
    let clearTarget: () -> Void
    @Environment(\.folioTheme) private var theme
    @State private var tab = "文件列表"

    private var sections: [(title: String, keys: [SettingKey])] { SettingsPage.appearance.sections }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    ForEach(sections[0].keys) { SettingRow(key: $0, highlighted: $0 == target).id($0) }
                }
                Section { preview }
                options
            }
            .formStyle(.grouped)
            .task(id: target) {
                guard let target else { return }
                if let section = sections.dropFirst().first(where: { $0.keys.contains(target) }) {
                    tab = section.title
                }
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(target, anchor: .center) }
            }
        }
    }

    private var options: some View {
        Section {
            Picker("调整外观", selection: Binding(get: { tab }, set: { selection in
                tab = selection
                clearTarget()
            })) {
                ForEach(sections.dropFirst(), id: \.title) { section in
                    Text(section.title).tag(section.title)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity)
            if let section = sections.first(where: { $0.title == tab }) {
                ForEach(section.keys) { key in
                    SettingRow(key: key, highlighted: target == key).id(key)
                }
            }
            if tab == "主题" {
                LabeledContent("主题文件") {
                    Button("导入主题…") { exchange = .importTheme }
                    Button("保存主题…") { exchange = .saveTheme }
                }
            }
        }
    }

    private var preview: some View {
        let sidebar = tab == "侧边栏"
        let metrics = sidebar ? theme.sidebarRows : theme.listRows
        return VStack(spacing: 0) {
            ForEach(Array(["设计稿", "项目文档", "Folio"].enumerated()), id: \.offset) { index, name in
                if theme.gridLines && !sidebar && index > 0 { Divider() }
                HStack(spacing: metrics.spacing) {
                    Image(systemName: sidebar ? "folder" : "folder.fill")
                        .font(.system(size: sidebar ? metrics.iconSize : metrics.fileIconSize))
                        .foregroundStyle(.tint)
                    Text(name).font(theme.font)
                    Spacer()
                    if !sidebar {
                        Text(["今天", "昨天", "周一"][index]).font(theme.metadataFont).foregroundStyle(.secondary)
                    }
                }
                .frame(height: metrics.rowHeight)
                .padding(.horizontal, 8)
                .background(.primary.opacity(theme.alternatingRows && !sidebar && index == 1 ? 0.055 : 0))
            }
        }
        .accessibilityLabel(sidebar ? "侧边栏预览" : "文件列表预览")
    }
}
#endif

struct AppearanceOptions: View {
    let key: SettingKey
    let options: [SettingOption]
    let selection: String
    let save: (SettingValue) -> Void

    var body: some View {
        HStack(spacing: key == .accent ? 10 : 16) {
            ForEach(options) { option in
                let selected = option.id == selection
                Button { save(.choice(option.id)) } label: {
                    if key == .appearance {
                        VStack(spacing: 7) {
                            thumbnail(option.id)
                                .frame(width: 72, height: 46)
                                .clipShape(.rect(cornerRadius: 6))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9).inset(by: -3)
                                        .stroke(.tint, lineWidth: selected ? 3 : 0)
                                }
                            Text(option.title).font(.caption)
                                .foregroundStyle(selected ? .primary : .secondary)
                        }
                        .padding(.vertical, 5)
                    } else {
                        Circle().fill(color(option.id)).frame(width: 20, height: 20)
                            .overlay {
                                if selected {
                                    Circle().inset(by: -3).stroke(.secondary, lineWidth: 1.5)
                                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                                        .shadow(radius: 1)
                                }
                            }
                    }
                }
                .buttonStyle(.plain)
                .help(option.title)
                .accessibilityIdentifier(key.rawValue + "." + option.id)
                .accessibilityLabel(option.title)
                .accessibilityValue(selected ? "已选中" : "未选中")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
    }

    private func color(_ id: String) -> AnyShapeStyle {
        if id == "system" {
            return AnyShapeStyle(AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center))
        }
        return AnyShapeStyle(FolioTheme.accentColor(id) ?? .accentColor)
    }

    private func thumbnail(_ mode: String) -> some View {
        HStack(spacing: 0) {
            if mode != "dark" { sampleWindow(dark: false) }
            if mode != "light" { sampleWindow(dark: true) }
        }
    }

    private func sampleWindow(dark: Bool) -> some View {
        LinearGradient(colors: dark ? [.purple, .indigo, .black] : [.cyan, .blue, .indigo],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(dark ? Color(white: 0.17) : .white)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 2) {
                            ForEach([Color.red, .yellow, .green], id: \.self) { color in
                                Circle().fill(color).frame(width: 4, height: 4)
                            }
                        }.padding(5)
                    }
                    .padding(.top, 14).padding(.leading, 6).offset(x: 1, y: 3)
            }
    }
}
