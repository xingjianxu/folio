#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SystemFileOpener: SystemFileOpening {
    func chooseApplication() async -> URL? {
        let panel = NSOpenPanel()
        panel.message = "选择用于打开所选项目的应用"
        panel.prompt = "打开"
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        guard let window = NSApp.keyWindow, await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.url
    }

    func open(_ url: URL, with application: URL?) async throws -> URL? {
        let configuration = NSWorkspace.OpenConfiguration()
        let workspace = NSWorkspace.shared
        if let application {
            return try await workspace.open([url], withApplicationAt: application,
                                             configuration: configuration).bundleURL
        }
        guard workspace.urlForApplication(toOpen: url) != nil else {
            throw ActionFailure.rejected("没有默认应用。请在“打开方式”中选择其他应用。")
        }
        return try await workspace.open(url, configuration: configuration).bundleURL
    }
}

extension BrowserOpen {
    static let shared = BrowserOpen(handler: SystemFileOpener())
}

struct BrowserOpenWithMenu: View {
    let context: CommandContext?

    var body: some View {
        Menu("打开方式") {
            if !BrowserOpen.shared.recentApplications.isEmpty {
                Section("最近使用的应用") {
                    ForEach(BrowserOpen.shared.recentApplications, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            open(.application(url))
                        }
                    }
                }
            }
            Button("其他应用…") {
                open(.chooseApplication)
            }
        }
        .disabled(context.map(BrowserCommand.open.isAvailable) != true)
    }

    private func open(_ method: BrowserOpen.Method) {
        guard let context, BrowserCommand.open.isAvailable(in: context) else { return }
        BrowserOpen.shared.begin(in: context.browser, method: method)
    }
}
#endif
