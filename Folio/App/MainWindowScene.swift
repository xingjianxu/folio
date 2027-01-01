#if os(macOS)
import SwiftUI

struct MainWindowScene: Scene {
    static let id = "main-browser"
    @State private var policy = MainWindowPolicy.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("Folio", id: Self.id, for: UUID.self) { $windowID in
            let preferred = policy.activeWindow == nil || policy.activeWindow == windowID
            MainWindowShell()
                .background(MainWindowAnchor(id: windowID, policy: policy))
                .handlesExternalEvents(preferring: preferred ? ["*"] : [], allowing: ["*"])
                .modifier(MenuBarDestination(window: windowID, policy: policy))
                .environment(\.tabWindow, TabWindow(id: windowID, policy: policy))
                .onAppear { policy.opened(windowID) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    WindowSessionStore.shared?.terminate()
                }
                .onDisappear {
                    WindowSessionStore.shared?.close(windowID)
                    policy.closed(windowID)
                }
        } defaultValue: {
            UUID()
        }
        .handlesExternalEvents(matching: ["*"])
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(width: 720, height: 480)
        .onChange(of: WindowVisibilityShortcut.isRequested(in: SettingsStore.shared.active), initial: true) { _, requested in
            WindowVisibilityShortcut.shared.update(requested: requested)
        }
        .onChange(of: policy.pendingMenu?.id, initial: true) {
            if let request = policy.pendingMenu {
                openWindow(id: Self.id, value: request.window)
            }
        }
        .commands {
            MainWindowCommands(policy: policy)
            BrowserCommands()
            FileClipboardCommands()
            CopyAsCommands()
            VisibilityCommands()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-FolioTestWindowSizes") {
                CommandMenu("测试窗口宽度") {
                    Button("并排放置两个窗口") {
                        guard let screen = NSApp.mainWindow?.screen?.visibleFrame else { return }
                        for (index, window) in NSApp.orderedWindows.prefix(2).enumerated() {
                            window.setFrameTopLeftPoint(NSPoint(
                                x: index == 0 ? screen.minX : screen.maxX - window.frame.width,
                                y: screen.maxY
                            ))
                        }
                    }
                    Button("重置窗口大小") {
                        guard let window = NSApp.mainWindow, let screen = window.screen?.visibleFrame else { return }
                        window.setFrame(CGRect(x: screen.minX + 40, y: screen.maxY - 520, width: 720, height: 480),
                                        display: true)
                    }
                    ForEach([520, 640, 720, 900], id: \.self) { width in
                        Button("\(width) pt") {
                            guard let window = NSApp.mainWindow else { return }
                            var frame = window.frame
                            frame.size.width = CGFloat(width)
                            if let screen = window.screen?.visibleFrame {
                                frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
                            }
                            window.setFrame(frame, display: true)
                        }
                    }
                }
            }
            #endif
        }
    }
}

private struct MainWindowCommands: Commands {
    let policy: MainWindowPolicy
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(policy.allowsMultiple ? "新建主窗口" : "打开主窗口") {
                openWindow(id: MainWindowScene.id, value: policy.windowToOpen())
            }
            .keyboardShortcut(SettingsStore.shared.active.shortcut(for: .window(.newWindow)))
        }
        CommandGroup(replacing: .appTermination) {
            Button("退出 Folio", action: FolioApplicationDelegate.quitFromMenu)
        }
        CommandGroup(after: .appSettings) {
            if MenuBarConfiguration.isAvailable {
                Button("显示 Folio 菜单栏", action: MenuBarConfiguration.show)
            }
            Toggle(
                policy.canChangeMode ? "允许多个主窗口" : "允许多个主窗口（请先关闭其他主窗口）",
                isOn: Binding(get: { policy.allowsMultiple }, set: policy.setAllowsMultiple)
            )
            .disabled(!policy.canChangeMode)
        }
    }
}
#endif
