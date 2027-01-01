#if os(macOS)
import SwiftUI

struct BrowserCommands: Commands {
    @FocusedValue(SpaceSwitcher.self) private var spaces
    @FocusedValue(PaneLayout.self) private var layout
    @FocusedValue(CommandPresentation.self) private var presentation
    @FocusedValue(\.browserCommandFocus) private var focus

    @FocusedValue(\.shortcutContext) private var scene

    private var context: CommandContext? {
        guard let layout, let presentation, !presentation.showsCenter, presentation.search == nil,
              spaces?.edit == nil else { return nil }
        var result = scene ?? CommandContext(layout: layout, presentation: presentation, focus: focus ?? .browser)
        guard result.layout === layout else { return nil }
        result.focus = focus ?? .browser
        return result
    }

    private func button(_ command: BrowserCommand) -> some View {
        let context = context
        let title = command.result(in: context?.layout).title
        let suffix = switch command {
        case .name, .delete, .transfer, .commandCenter, .fullSearch, .history, .undoOperation: "…"
        default: ""
        }
        return Button(title + suffix) {
            // Also protect AppKit field editors and native panels outside the SwiftUI focus tree.
            guard let context, let window = NSApp.keyWindow, !window.isSheet, window.attachedSheet == nil,
                  !ShortcutInput.protectsInput(in: window) else { return }
            command.perform(in: context)
        }
        .keyboardShortcut(context?.focus == .browser ? shortcut(for: command) : nil)
        .disabled(context.map(command.isAvailable) != true)
    }

    private func shortcut(for command: BrowserCommand) -> KeyboardShortcut? {
        SettingsStore.shared.active.shortcut(for: command)
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            button(.window(.newTab))
            button(.window(.closeTab))
            button(.window(.reopenClosedTab))
            button(.window(.closeWindow))
            Divider()
            button(.open)
            BrowserOpenWithMenu(context: context)
            Divider()
            button(.name(.newFolder))
            button(.name(.newFile))
            button(.name(.newClipboardFile))
            button(.name(.rename))
            button(.delete)
            Divider()
            button(.transfer(.copy))
            button(.transfer(.move))
            button(.transfer(.createSymlink))
            Divider()
            button(.collect)
            button(.shelfPopover)
            button(.shelfPanel)
            Divider()
            button(.history)
            button(.undoOperation)
        }
        CommandGroup(after: .toolbar) {
            Menu("切换视图") {
                ForEach(FileViewKind.allCases, id: \.self) { kind in button(.window(.view(kind))) }
            }
            button(.window(.sidebar))
            button(.window(.inspector))
            button(.toggleSplit)
            button(.switchPane)
            Divider()
            button(.reverseSort)
        }
        CommandMenu("浏览") {
            button(.commandCenter)
            button(.window(.path))
            button(.window(.addRemoteStorage))
            button(.window(.networkConnections))
            button(.window(.previousTab))
            button(.window(.nextTab))
            button(.fullSearch(""))
            if let spaces {
                Menu("工作空间") {
                    SpaceMenu(spaces: spaces)
                }
                .disabled(context?.acceptsCommands != true)
            }
            Divider()
            button(.back)
            button(.forward)
            button(.parent)
            Divider()
            if let window = context?.displayedList.directory?.window,
               window.total > DirectoryWindow.selectionLimit {
                Text("反选及条件选择限 \(DirectoryWindow.selectionLimit) 项以内")
            }
            if let pane = context?.layout?.activePane {
                Menu("选择模式") { SelectionModePicker(pane: pane) }
                    .disabled(context?.acceptsBrowserCommands != true)
            }
            button(.selectAll)
            button(.selection(.invert))
            button(.clearSelection)
            button(.selection(.matches))
            Menu("按相似属性选择") {
                button(.selection(.sameExtension))
                button(.selection(.sameName))
                button(.selection(.sameSize))
                button(.selection(.sameDay))
                button(.selection(.sameKind))
                button(.selection(.sameVisibility))
            }
            Divider()
            button(.selection(.save))
            button(.selection(.restore))
            button(.selection(.undo))
            button(.selection(.redo))
        }
    }
}
#endif
