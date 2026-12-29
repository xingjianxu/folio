import SwiftUI

private extension PaneLinkGroup.Tint {
    var color: Color {
        switch self {
        case .blue: .blue
        case .orange: .orange
        case .green: .green
        case .purple: .purple
        case .pink: .pink
        }
    }
}

struct LinkGroupBadge: View {
    let group: PaneLinkGroup
    let paused: Bool

    var body: some View {
        let title = "联动组「\(group.name)」 · \(group.tint.rawValue)"
        HStack(spacing: 3) {
            Image(systemName: paused ? "pause.circle.fill" : "circle.fill")
                .foregroundStyle(group.tint.color)
            Text(group.name).lineLimit(1).truncationMode(.middle)
        }
        .font(.caption)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(group.tint.color.opacity(0.15), in: Capsule())
        .frame(maxWidth: 76)
        .help(paused ? "\(title)\n对应目录不可用，已暂停接收路径和选择。" : title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(paused ? "\(title)，对应目录不可用" : title)
        .accessibilityIdentifier(paused ? "paneLinkPaused" : "paneLinkGroup")
    }
}

struct NewLinkGroup: View {
    let layout: PaneLayout
    let pane: PaneState
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var tint = PaneLinkGroup.Tint.blue

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建联动组").font(.headline)
            TextField("组名", text: $name).accessibilityIdentifier("paneLinkName")
            Picker("颜色", selection: $tint) {
                ForEach(PaneLinkGroup.Tint.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            Text("各栏从加入时的目录开始，联动相对路径、选择和缩放。找不到对应目录时，将保留原位置。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("创建") {
                    layout.createLinkGroup(name, tint: tint, for: pane)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(layout.availableLinkName(name) == nil || !layout.canLink(pane))
            }
        }
        .frame(width: 330)
        .padding(20)
    }
}
