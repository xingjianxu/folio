import SwiftUI

struct SaveSettingsButton: View {
    let profile: SettingsProfile
    @Binding var failure: String?
    let changes: () -> [SettingKey: SettingValue]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button("保存") {
            do {
                try SettingsStore.shared.update(changes(), editing: profile)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
        .keyboardShortcut(.defaultAction)
    }
}
