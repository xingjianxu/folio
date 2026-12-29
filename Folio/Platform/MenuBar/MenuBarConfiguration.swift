import AppKit

@MainActor
enum MenuBarConfiguration {
    static let hiddenKey = "FolioMenuBarHidden"
    private static var controller: MenuBarController?

    static let defaults: UserDefaults = {
        if let defaults = FolioConfiguration.defaults { return defaults }
        let suffix = FolioConfiguration.dataDirectory.deletingLastPathComponent().lastPathComponent
        return UserDefaults(suiteName: "cn.bixlab.Folio.Native.MenuTests.\(suffix)")!
    }()

    static var isAvailable: Bool {
        #if DEBUG
        if FolioConfiguration.isTesting {
            return ProcessInfo.processInfo.arguments.contains("--test-menu-bar")
        }
        #endif
        return true
    }

    static func show() {
        guard isAvailable, controller == nil else { return }
        defaults.removeObject(forKey: hiddenKey)
        controller = MenuBarController()
    }

    static func hide() {
        defaults.set(true, forKey: hiddenKey)
        controller?.stop()
        controller = nil
    }

    static func startIfEnabled() {
        if isAvailable && !defaults.bool(forKey: hiddenKey) { show() }
    }
}
