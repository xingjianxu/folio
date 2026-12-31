#if os(macOS)
import AppKit
import UniformTypeIdentifiers

@MainActor
enum BackupFilePanel {
    static func choose(prompt: String = "选择备份") async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = prompt
        return await chooseURL(panel)
    }

    static func destination(named name: String, type: UTType) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        return await chooseURL(panel)
    }

    private static func chooseURL(_ panel: NSSavePanel) async -> URL? {
        await withCheckedContinuation { continuation in
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: finish)
            } else {
                panel.begin(completionHandler: finish)
            }
        }
    }
}
#endif
