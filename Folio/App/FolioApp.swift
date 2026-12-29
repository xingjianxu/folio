import SwiftUI

@main
struct FolioApp: App {
    @NSApplicationDelegateAdaptor(FolioApplicationDelegate.self) private var applicationDelegate

    #if DEBUG
    init() { WindowTimingProbe.begin() }
    #endif

    var body: some Scene {
        MainWindowScene()
        Settings {
            SettingsWindow()
                .modifier(FolioThemeModifier())
        }
    }
}
