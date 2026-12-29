import SwiftUI

@main
struct FolioApp: App {
    @NSApplicationDelegateAdaptor(FolioApplicationDelegate.self) private var applicationDelegate

    var body: some Scene {
        MainWindowScene()
        Settings {
            SettingsWindow()
                .modifier(FolioThemeModifier())
        }
    }
}
