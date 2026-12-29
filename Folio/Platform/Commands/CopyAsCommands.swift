#if os(macOS)
import SwiftUI

@MainActor
extension CopyAsSelection {
    func copy(_ format: CopyAsFormat) {
        if let text = text(format) { PathClipboard.copy(text) }
    }

    func copyList(_ format: CopyListFormat) {
        if let rows = values(.name), let text = format.render(rows, header: CopyAsFormat.name.rawValue) {
            PathClipboard.copy(text)
        }
    }

    func copyPreset(_ preset: CopyPreset) {
        if let text = preset.text(in: self) { PathClipboard.copy(text) }
    }

    func editPresets() {
        guard let window = NSApp.keyWindow, !window.isSheet, window.attachedSheet == nil else { return }
        let sheet = NSWindow()
        sheet.styleMask = [.titled]
        sheet.contentViewController = NSHostingController(
            rootView: CopyPresetEditor(store: .shared, sample: firstRow) { [weak sheet] in
                if let sheet { sheet.sheetParent?.endSheet(sheet) }
            }
            .background(CreationEditorKeys())
        )
        window.beginSheet(sheet)
    }
}

struct CopyAsCommands: Commands {
    @FocusedValue(PaneLayout.self) private var layout
    @FocusedValue(CommandPresentation.self) private var presentation
    @FocusedValue(\.browserCommandFocus) private var focus

    private var selection: CopyAsSelection? {
        guard let layout, let presentation, !presentation.showsCenter else { return nil }
        return CommandContext(layout: layout, presentation: presentation, focus: focus ?? .browser)
            .copyAsSelection
    }

    private var activeSelection: CopyAsSelection? {
        guard let window = NSApp.keyWindow, !window.isSheet, window.attachedSheet == nil,
              !(window.firstResponder is NSText) else { return nil }
        return selection
    }

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            let current = selection
            let presets = CopyPresetStore.shared.presets
            Menu("复制为") {
                ForEach(CopyAsFormat.allCases, id: \.self) { format in
                    Button(format.rawValue) { activeSelection?.copy(format) }
                        .keyboardShortcut(SettingsStore.shared.active.shortcut(for: .window(.copyAs(format))))
                        .disabled(current?.supports(format) != true)
                }
                Divider()
                Menu("文件名列表") {
                    ForEach(CopyListFormat.allCases, id: \.self) { format in
                        Button(format.title) { activeSelection?.copyList(format) }
                            .keyboardShortcut(SettingsStore.shared.active.shortcut(for: .window(.copyList(format))))
                    }
                }
                if !presets.isEmpty {
                    Menu("已存预设") {
                        ForEach(presets) { preset in
                            Button(preset.name) { activeSelection?.copyPreset(preset) }
                                .keyboardShortcut(SettingsStore.shared.active.shortcut(for: .window(.copyPreset, preset.id.uuidString)))
                                .disabled(current.map { preset.supports($0) } != true)
                        }
                    }
                }
                Button("管理格式预设…") { activeSelection?.editPresets() }
                    .keyboardShortcut(SettingsStore.shared.active.shortcut(for: .window(.editCopy)))
            }
            .disabled(current == nil)
        }
    }
}
#endif
