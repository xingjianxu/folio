#if os(macOS)
import Carbon.HIToolbox
import SwiftUI

/// Keep the text system's selection, marked text and undo stack intact while
/// SwiftUI updates the surrounding sheet, including after a failed save.
struct EditableSourceText: NSViewRepresentable {
    let document: TextEditDocument
    let close: () -> Void
    private static let editors = NSHashTable<Coordinator>.weakObjects()

    static func uses(_ volume: VolumeReceipt) -> Bool {
        editors.allObjects.contains { editor in
            guard editor.document.changed || editor.document.saving,
                  let path = editor.document.savedReference?.reference.address.local.path else { return false }
            return volume.contains(String(decoding: path, as: UTF8.self))
        }
    }

    static func canTerminate() -> Bool {
        guard let editor = editors.allObjects.first(where: {
            $0.document.saving || $0.document.changed
        }) else { return true }
        // Present the prompt after AppKit has cancelled the quit request.
        DispatchQueue.main.async {
            editor.text?.window?.makeKeyAndOrderFront(nil)
            editor.close()
        }
        return false
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let document: TextEditDocument
        let close: () -> Void
        weak var text: NSTextView?
        var monitor: Any?
        private let history = UndoManager()

        init(_ editor: EditableSourceText) {
            document = editor.document
            close = editor.close
            super.init()
            for name: Notification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(updateAfterHistoryChange),
                                                       name: name, object: history)
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { history }

        func textDidChange(_ notification: Notification) {
            guard !history.isUndoing, !history.isRedoing else { return }
            document.noteChange(true)
        }

        @objc private func updateAfterHistoryChange() {
            document.noteChange(history.canUndo)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = PlainSourceView(usingTextLayoutManager: true)
        text.newline = document.source.newline
        text.isRichText = false
        text.importsGraphics = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.smartInsertDeleteEnabled = false
        text.allowsUndo = true
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 6, height: 8)
        text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        text.string = document.source.text
        text.setAccessibilityLabel("编辑文本")
        text.setAccessibilityIdentifier("textEditBody")
        text.delegate = context.coordinator
        scroll.documentView = text
        context.coordinator.text = text
        document.prepareTextForSave = { [weak text] in
            guard let text else { return nil }
            text.breakUndoCoalescing()
            text.isEditable = false
            return text.string
        }
        Self.editors.add(context.coordinator)
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak text] event in
            guard let text, let window = text.window, window.isKeyWindow, event.window === window
            else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            // The gallery also handles Return, Space and arrow keys. Give the
            // text system (including marked input) first refusal in this sheet.
            if window.firstResponder === text {
                let key = Int(event.keyCode)
                let arrow = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(key)
                let typing = [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space].contains(key)
                if arrow || (typing && modifiers.isEmpty) {
                    text.keyDown(with: event)
                    return nil
                }
            }
            guard modifiers == .command, !text.hasMarkedText(), let shortcut = event.shortcut else { return event }
            switch shortcut.key.character {
            case "a" where window.firstResponder === text: text.selectAll(nil)
            case "w": close()
            default: return event
            }
            return nil
        }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.text?.isEditable = !document.saving
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        editors.remove(coordinator)
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

private final class PlainSourceView: NSTextView {
    var newline = "\n"

    override func insertNewline(_ sender: Any?) {
        insertText(newline, replacementRange: selectedRange())
    }

    override func paste(_ sender: Any?) {
        guard let string = NSPasteboard.general.string(forType: .string) else { return }
        let text = string.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: newline)
        insertText(text, replacementRange: selectedRange())
    }
}
#endif
