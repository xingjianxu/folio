#if os(macOS)
import SwiftUI

/// The system Edit menu looks for copy: and paste: in the responder chain.
/// Text editors and sheets have first refusal. Each window retains its own
/// workspace so a paste always addresses the currently active pane.
struct FileClipboardHost: NSViewRepresentable {
    let workspace: WorkspaceState
    let presentation: CommandPresentation
    @FocusedValue(\.browserCommandFocus) private var focus

    init(workspace: WorkspaceState, presentation: CommandPresentation) {
        self.workspace = workspace
        self.presentation = presentation
    }

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) { view.content = self }

    final class Host: NSView {
        var content: FileClipboardHost?
        private let actions = ClipboardResponder()

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window.nextResponder === actions {
                window.nextResponder = actions.nextResponder
            }
            super.viewWillMove(toWindow: newWindow)
            actions.host = self
            actions.nextResponder = newWindow?.nextResponder
            newWindow?.nextResponder = actions
        }

        var browser: BrowserState? {
            guard let content, !content.presentation.showsCenter, let window, window.isKeyWindow,
                  window.attachedSheet == nil, !ShortcutInput.protectsInput(in: window) else { return nil }
            let context = CommandContext(layout: content.workspace.layout,
                                         presentation: content.presentation, focus: content.focus ?? .browser)
            guard context.acceptsCommands, context.hasDirectory, !PaneTransfer.unavailable(context.browser)
            else { return nil }
            return context.browser
        }
    }
}

private final class ClipboardResponder: NSResponder, NSUserInterfaceValidations {
    weak var host: FileClipboardHost.Host?
    private var busy = false

    private var selection: TransferSelection? {
        guard let browser = host?.browser, let folder = browser.directory?.resource else { return nil }
        let selection = TransferSelection.capture(in: browser, origin: folder)
        guard browser.selectionIsCurrent,
              (selection.batch?.selected ?? selection.items).count == browser.selectedIDs.count,
              selection.problem(.copy, destination: nil) == nil else { return nil }
        return selection
    }

    private var canPaste: Bool {
        !busy && host?.browser?.directory?.resource?.capabilities.write == true &&
            NSPasteboard.general.availableType(from: [FileClipboard.reference, .fileURL]) != nil
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? selection != nil : canPaste
    }

    @objc func copy(_ sender: Any?) {
        guard let selection else { return }
        do {
            try FileClipboard.write(selection.items, from: selection.origin.id.source, to: .general,
                                    validating: selection.batch?.selected)
        } catch { show(error) }
    }

    @objc func paste(_ sender: Any?) {
        let shiftMenuClick = sender is NSMenuItem && NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        pasteFiles(.copy, verify: shiftMenuClick)
    }
    @objc func pasteAndVerify(_ sender: Any?) { pasteFiles(.copy, verify: true) }
    @objc func moveHere(_ sender: Any?) {
        let shiftMenuClick = sender is NSMenuItem && NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        pasteFiles(.move, verify: shiftMenuClick)
    }
    @objc func moveHereAndVerify(_ sender: Any?) { pasteFiles(.move, verify: true) }

    private func pasteFiles(_ kind: TransferKind, verify: Bool = false) {
        guard canPaste, let browser = host?.browser, let localFiles = browser.localFiles,
              let target = browser.directory?.resource else { return }
        let source = localFiles.context.source
        let board = NSPasteboard.general
        let change = board.changeCount
        do {
            let files = try FileClipboard.read(board)
            busy = true
            Task {
                defer { busy = false }
                do {
                    let action = try await files.action(kind, to: target, in: source, verify: verify, page: localFiles.page)
                    guard host?.browser === browser, browser.directory?.resource?.id == target.id,
                          browser.currentLocation == target.transferLocation,
                          localFiles.context.source == source, board.changeCount == change else {
                        throw ActionFailure.rejected("剪贴板或当前目标已更改，请重新粘贴。")
                    }
                    _ = try await localFiles.actions.submit(action)
                } catch { show(error) }
            }
        } catch { show(error) }
    }

    private func show(_ error: Error) {
        guard let window = host?.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "无法完成文件操作"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window)
    }
}

extension WindowAction {
    @discardableResult @MainActor func sendClipboardAction() -> Bool {
        let selector: Selector
        switch self {
        case .clipboardCopy: selector = #selector(ClipboardResponder.copy(_:))
        case .paste: selector = #selector(ClipboardResponder.paste(_:))
        case .pasteAndVerify: selector = #selector(ClipboardResponder.pasteAndVerify(_:))
        case .moveHere: selector = #selector(ClipboardResponder.moveHere(_:))
        case .moveHereAndVerify: selector = #selector(ClipboardResponder.moveHereAndVerify(_:))
        default: return false
        }
        guard let responder = NSApp.target(forAction: selector) as? ClipboardResponder else { return false }
        return NSApp.sendAction(selector, to: responder, from: nil)
    }
}

struct FileClipboardCommands: Commands {
    static let pasteVerifyTitle = "粘贴并校验"
    static let moveHereTitle = "将项目移到这里"
    static let moveHereVerifyTitle = "将项目移到这里并校验"

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button(Self.pasteVerifyTitle) {
                NSApp.sendAction(#selector(ClipboardResponder.pasteAndVerify(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("v", modifiers: [.shift, .command])

            Button(Self.moveHereTitle) {
                NSApp.sendAction(#selector(ClipboardResponder.moveHere(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("v", modifiers: [.option, .command])

            Button(Self.moveHereVerifyTitle) {
                NSApp.sendAction(#selector(ClipboardResponder.moveHereAndVerify(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("v", modifiers: [.option, .shift, .command])
        }
    }

    @MainActor
    static func prepareClipboardItems(in menu: NSMenu, requireMainSubmenu: Bool = true) {
        if menu === NSApp.mainMenu {
            for item in menu.items {
                if let submenu = item.submenu {
                    prepareClipboardItems(in: submenu, requireMainSubmenu: requireMainSubmenu)
                }
            }
            return
        }
        if requireMainSubmenu {
            guard menu.supermenu === NSApp.mainMenu else { return }
        }
        bindResponderAction(in: menu, title: pasteVerifyTitle, selector: #selector(ClipboardResponder.pasteAndVerify(_:)))
        bindResponderAction(in: menu, title: moveHereTitle, selector: #selector(ClipboardResponder.moveHere(_:)))
        bindResponderAction(in: menu, title: moveHereVerifyTitle, selector: #selector(ClipboardResponder.moveHereAndVerify(_:)))
        pairShiftAlternate(
            in: menu,
            normal: {
                !$0.isAlternate && $0.keyEquivalent.lowercased() == "v" &&
                    $0.keyEquivalentModifierMask == .command
            },
            alternateTitle: pasteVerifyTitle,
            alternateMask: [.command, .shift]
        )
        pairShiftAlternate(
            in: menu,
            normal: { !$0.isAlternate && $0.title == moveHereTitle },
            alternateTitle: moveHereVerifyTitle,
            alternateMask: [.option, .command, .shift]
        )
    }

    /// Route clipboard menu items directly through AppKit's responder chain so
    /// `ClipboardResponder.validateUserInterfaceItem` disables them automatically
    /// in text editors, sheets, inline renames, or when the pasteboard has no files.
    @MainActor
    private static func bindResponderAction(in menu: NSMenu, title: String, selector: Selector) {
        guard let item = menu.items.first(where: { $0.title == title }) else { return }
        if item.target != nil { item.target = nil }
        if item.action != selector { item.action = selector }
    }

    @MainActor
    private static func pairShiftAlternate(
        in menu: NSMenu,
        normal matchesNormal: (NSMenuItem) -> Bool,
        alternateTitle: String,
        alternateMask: NSEvent.ModifierFlags
    ) {
        guard let normalIndex = menu.items.firstIndex(where: matchesNormal),
              let alternateIndex = menu.items.firstIndex(where: { $0.title == alternateTitle }),
              normalIndex != alternateIndex else { return }
        let alternate = menu.items[alternateIndex]
        if alternateIndex != normalIndex + 1 {
            menu.removeItem(at: alternateIndex)
            guard let updatedNormalIndex = menu.items.firstIndex(where: matchesNormal) else {
                menu.addItem(alternate)
                return
            }
            menu.insertItem(alternate, at: updatedNormalIndex + 1)
        }
        if alternate.keyEquivalent != "v" { alternate.keyEquivalent = "v" }
        if alternate.keyEquivalentModifierMask != alternateMask {
            alternate.keyEquivalentModifierMask = alternateMask
        }
        if !alternate.isAlternate { alternate.isAlternate = true }
    }
}
#endif
