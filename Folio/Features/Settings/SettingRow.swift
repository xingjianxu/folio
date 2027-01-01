import SwiftUI

@Observable
final class SettingsDrafts {
    var values: [SettingKey: String] = [:]

    func discardChanges(from old: SettingsProfile, to new: SettingsProfile) {
        values = values.filter { old.id == new.id && old[$0.key] == new[$0.key] }
    }
}

struct SettingRow: View {
    let key: SettingKey
    var highlighted = false
    private let store = SettingsStore.shared
    private var value: SettingValue { store.active[key] }
    @State private var error: String?
    @State private var systemConflict = false

    private func save(_ value: SettingValue) {
        do { try store.update([key: value]) }
        catch { self.error = error.localizedDescription }
    }

    var body: some View {
        LabeledContent(key.definition.title) {
            control
            if value != key.definition.defaultValue {
                Button("恢复默认值", systemImage: "arrow.uturn.backward.circle") {
                    save(key.definition.defaultValue)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("恢复“\(key.definition.title)”的默认值")
                .accessibilityIdentifier("reset-" + key.rawValue)
            }
        }
        .foregroundStyle(highlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .alert("无法保存设置", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("好") {} } message: { Text(error ?? "") }
    }

    @ViewBuilder
    private var control: some View {
        switch (key.definition.control, value) {
        case let (.locationItems, .locationItems(items)):
            SidebarLocationSettingsButton(count: items.visible.count)
        case let (.pointerMappings, .pointerMappings(mappings)):
            PointerSettingsButton(mappings: mappings)
        case let (.contextMenus, .contextMenus(settings)):
            ContextMenuSettingsButton(settings: settings)
        case let (.formatting, .formatting(rules)):
            FormattingSettingsButton(rules: rules)
        case let (.visibility, .visibility(layers)):
            VisibilitySettingsButton(layers: layers)
        case let (.toggle, .flag(enabled)):
            #if os(macOS)
            if key == .systemWindowVisibility && enabled && !WindowVisibilityShortcut.shared.isRegistered {
                Label("⌥F1 已被占用", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            #endif
            if key == .systemCommandCenter && enabled && systemConflict {
                Label("系统键位已被占用", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Toggle(key.definition.title, isOn: Binding(
                get: { enabled }, set: { save(.flag($0)) }
            ))
            .labelsHidden()
            .accessibilityIdentifier(key.rawValue)
            #if os(macOS)
            .onChange(of: enabled, initial: true) {
                systemConflict = key == .systemCommandCenter && enabled && !SystemShortcut.centerAvailable()
            }
            #endif
        case let (.picker(_, options), .choice(selection)) where key == .appearance || key == .accent:
            AppearanceOptions(key: key, options: options, selection: selection, save: save)
        case let (.picker(_, options), .choice(selection)):
            Picker(key.definition.title, selection: Binding(
                get: { selection }, set: { save(.choice($0)) }
            )) {
                ForEach(options) { option in Text(option.title).tag(option.id) }
            }
            .fixedSize()
            .labelsHidden()
            .accessibilityIdentifier(key.rawValue)
        case let (.integer(_, range), .integer(number)):
            IntegerSettingField(key: key, number: number, range: range, save: save)
                .labelsHidden()
                .id(number)
        default:
            EmptyView()
        }
    }
}

private struct IntegerSettingField: View {
    let key: SettingKey
    let number: Int
    let range: ClosedRange<Int>
    let save: (SettingValue) -> Void
    @Environment(SettingsDrafts.self) private var drafts
    private var draft: String? { drafts.values[key] }

    private var validNumber: Int? {
        guard let value = Int(draft ?? String(number)), range.contains(value) else { return nil }
        return value
    }

    var body: some View {
        HStack {
            if validNumber == nil {
                Text("请输入 \(String(range.lowerBound))–\(String(range.upperBound)) 的整数")
                    .foregroundStyle(.red)
                    .font(.caption)
            }
            TextField(key.definition.title, text: Binding(get: { draft ?? String(number) }, set: { drafts.values[key] = $0 }))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(key.rawValue)
                .frame(width: 80)
                .onSubmit { apply() }
            Button("应用", action: apply)
                .accessibilityIdentifier("apply-" + key.rawValue)
                .disabled(validNumber == nil || validNumber == number)
        }
    }

    private func apply() {
        if let validNumber, validNumber != number { save(.integer(validNumber)) }
    }
}
