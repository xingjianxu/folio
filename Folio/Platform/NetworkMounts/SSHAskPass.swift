import AppKit

/// OpenSSH invokes the signed executable separately for each challenge. This mode
/// neither initializes Folio nor reads a stored secret. Only the SSH pipe gets the reply.
@main
enum FolioEntry {
    @MainActor static func main() {
        let env = ProcessInfo.processInfo.environment
        if env["FOLIO_ASKPASS"] == "1", env["SSH_ASKPASS"] == Bundle.main.executableURL?.path,
           CommandLine.arguments.count == 2 {
            let prompt = CommandLine.arguments[1]
            let confirm = env["SSH_ASKPASS_PROMPT"] == "confirm" || prompt.contains("(yes/no")
            let notice = env["SSH_ASKPASS_PROMPT"] == "none"
            let application = NSApplication.shared
            application.setActivationPolicy(.accessory)
            application.finishLaunching()
            let alert = NSAlert()
            alert.messageText = confirm ? "确认 SSH 主机指纹" : "SSH 身份验证"
            alert.informativeText = prompt
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
            if !confirm && !notice {
                alert.accessoryView = field
                alert.window.initialFirstResponder = field
            }
            alert.addButton(withTitle: confirm ? "信任并连接" : "继续").keyEquivalent = confirm ? "" : "\r"
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            application.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { exit(1) }
            let reply = confirm ? "yes" : field.stringValue
            try? FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
            exit(0)
        }
        FolioApp.main()
    }
}
