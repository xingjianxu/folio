import SwiftUI

struct SidebarLocationSettingsButton: View {
    let count: Int
    @State private var presented = false

    var body: some View {
        Button("配置位置…（已选 \(count) 项）") { presented = true }
            .accessibilityIdentifier(SettingKey.locationItems.rawValue)
            .sheet(isPresented: $presented) { SidebarLocationEditor() }
    }
}

private struct SidebarLocationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    private let store = SettingsStore.shared

    var body: some View {
        let items = store.active.locationItems
        VStack(alignment: .leading, spacing: 12) {
            Text("位置项目").font(.headline)
            Text("勾选要显示的项目，拖动行调整顺序。磁盘和云盘仅在可用时显示。")
                .foregroundStyle(.secondary).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(items.order, id: \.self) { place in
                    HStack(spacing: 10) {
                        Toggle(place.title, isOn: Binding(
                            get: { items.visible.contains(place) },
                            set: { visible in
                                edit {
                                    if visible { $0.visible.insert(place) } else { $0.visible.remove(place) }
                                }
                            }
                        ))
                        .labelsHidden()
                        .accessibilityIdentifier("location.toggle." + place.rawValue)
                        Image(systemName: place.symbol)
                            .foregroundStyle(.tint)
                            .frame(width: 20)
                        Text(place.title)
                        Spacer()
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .contextMenu {
                        if let index = items.order.firstIndex(of: place) {
                            Button("上移") { edit { $0.move(place, onto: items.order[index - 1]) } }
                                .disabled(index == 0)
                            Button("下移") { edit { $0.move(place, onto: items.order[index + 1]) } }
                                .disabled(index == items.order.count - 1)
                        }
                    }
                }
                .onMove { offsets, destination in
                    edit { $0.move(from: offsets, to: destination) }
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if let failure { Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            HStack {
                Button("恢复默认值") { edit { $0 = .init() } }
                    .disabled(items == .init())
                    .accessibilityIdentifier("location.reset")
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("location.done")
            }
        }
        .padding(20)
        .frame(width: 400, height: 570)
    }

    private func edit(_ change: (inout SidebarLocationSettings) -> Void) {
        do {
            try store.editLocations(change)
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}
