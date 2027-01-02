import AppKit

final class FolioApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.registerServicesMenuSendTypes([.fileURL], returnTypes: [])
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification, NSMenu.didBeginTrackingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(prepareMenu(_:)), name: name, object: nil)
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-FolioTestDarkContrast") {
            NSApp.appearance = NSAppearance(named: .accessibilityHighContrastDarkAqua)
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        CommandLineInstaller.checkAtLaunch()
        MacInbox.shared.start()
        MenuBarConfiguration.startIfEnabled()
        if !FolioConfiguration.usesSamples {
            let context = FolioContext.shared
            Task { await context.network.monitor() }
            Task {
                var failures = await context.information.retireItemPins()
                if let warning = SettingsStore.shared.itemPinCleanupWarning {
                    failures.append(warning)
                }
                if !failures.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "旧置顶数据清理未完成"
                    alert.informativeText = (failures + ["请处理上述问题后重新打开 Folio。"]).joined(separator: "\n")
                    alert.addButton(withTitle: "好")
                    alert.runModal()
                }
                await context.information.startIndex()
            }
        }
    }

    @MainActor @objc private func prepareMenu(_ notification: Notification) {
        if let menu = notification.object as? NSMenu {
            BrowserCommands.prepareDeleteItems(in: menu)
            FileClipboardCommands.prepareClipboardItems(in: menu)
        }
    }

    // Ask document-modal editors before AppKit starts the termination process.
    @MainActor static func quitFromMenu() {
        guard canCloseEditors() else { return }
        NSApp.terminate(nil)
    }

    @MainActor private static func canCloseEditors() -> Bool {
        EditableSourceText.canTerminate() && ImageEditActivity.canTerminate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.canCloseEditors() else { return .terminateCancel }
        guard !FolioConfiguration.usesSamples else { return .terminateNow }
        guard FolioContext.shared.network.canTerminate else {
            let alert = NSAlert()
            alert.messageText = "网络连接尚未处理完毕"
            alert.informativeText = "请先完成或取消正在进行的连接操作，并卸载未能保存卷信息的连接。其他已挂载的卷会保留。"
            alert.addButton(withTitle: "好")
            alert.runModal()
            return .terminateCancel
        }
        let operations = FolioContext.shared.operations
        if operations.hasActiveJobs || TerminalSession.hasRunningShells {
            if !FolioConfiguration.isTesting || ProcessInfo.processInfo.arguments.contains("--test-quit-confirmation") {
                let alert = NSAlert()
                alert.messageText = "退出 Folio？"
                var warnings = [String]()
                if operations.hasActiveJobs { warnings.append("未完成的文件任务将在停止后保留进度。下次打开时请核对后继续。") }
                if TerminalSession.hasRunningShells { warnings.append("终端会话和其中运行的程序将结束。") }
                alert.informativeText = warnings.joined(separator: "\n")
                alert.addButton(withTitle: "取消")
                alert.addButton(withTitle: "停止并退出")
                guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            }
        }
        Task {
            do {
                try await operations.prepareToQuit()
                await ShelfStore.shared?.waitForWrites()
                TerminalSession.closeAll()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                sender.presentError(error)
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
