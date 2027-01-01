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
        let title = Self.title(for: command, in: context?.layout)
        let replacesWithShift = command == .delete || command == .permanentDelete
        let keyHint: String? = if replacesWithShift, let context {
            MenuShortcuts(context: context, profile: SettingsStore.shared.active, showHints: true)?
                .hint(for: command)?.title
        } else {
            nil
        }
        return Button(title + (keyHint.map { "（\($0)）" } ?? "")) {
            // Also protect AppKit field editors and native panels outside the SwiftUI focus tree.
            guard let context, let window = NSApp.keyWindow, !window.isSheet, window.attachedSheet == nil,
                  !ShortcutInput.protectsInput(in: window) else { return }
            command.perform(in: context)
        }
        .keyboardShortcut(!replacesWithShift && context?.focus == .browser ? shortcut(for: command) : nil)
        .disabled(context.map(command.isAvailable) != true)
    }

    private static func title(for command: BrowserCommand, in layout: PaneLayout?) -> String {
        let title = command.result(in: layout).title
        switch command {
        case .name, .delete, .permanentDelete, .transfer, .commandCenter, .fullSearch, .history, .undoOperation:
            return title + "…"
        default:
            return title
        }
    }

    static func prepareDeleteItems(in menu: NSMenu) {
        if menu === NSApp.mainMenu {
            for item in menu.items {
                if let submenu = item.submenu { prepareDeleteItems(in: submenu) }
            }
            return
        }
        guard menu.supermenu === NSApp.mainMenu else { return }
        let normalTitle = title(for: .delete, in: nil)
        let alternateTitle = title(for: .permanentDelete, in: nil)
        for (normal, alternate) in zip(menu.items, menu.items.dropFirst())
        where normal.title.hasPrefix(normalTitle) && alternate.title.hasPrefix(alternateTitle) {
            if !alternate.isAlternate {
                alternate.useShiftAlternate(after: normal)
            }
            return
        }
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
            button(.permanentDelete)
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
