import AppKit

final class FolioApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.registerServicesMenuSendTypes([.fileURL], returnTypes: [])
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-FolioTestDarkContrast") {
            NSApp.appearance = NSAppearance(named: .accessibilityHighContrastDarkAqua)
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MacInbox.shared.start()
        MenuBarConfiguration.startIfEnabled()
        if !FolioConfiguration.usesSamples {
            Task { await FolioContext.shared.information.startIndex() }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard EditableSourceText.canTerminate(), ImageEditActivity.canTerminate() else { return .terminateCancel }
        guard !FolioConfiguration.usesSamples else { return .terminateNow }
        let operations = FolioContext.shared.operations
        let terminals = TerminalSessions.shared
        if operations.hasActiveJobs || terminals.hasRunningShells {
            if !FolioConfiguration.isTesting || ProcessInfo.processInfo.arguments.contains("--test-quit-confirmation") {
                let alert = NSAlert()
                alert.messageText = "退出 Folio？"
                var warnings = [String]()
                if operations.hasActiveJobs { warnings.append("未完成的文件任务将在停止后保留进度。下次打开时请核对后继续。") }
                if terminals.hasRunningShells { warnings.append("终端会话和其中运行的程序将结束。") }
                alert.informativeText = warnings.joined(separator: "\n")
                alert.addButton(withTitle: "取消")
                alert.addButton(withTitle: "停止并退出")
                guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            }
        }
        Task {
            do {
                try await operations.prepareToQuit()
                terminals.closeAll()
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
