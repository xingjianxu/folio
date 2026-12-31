#if os(macOS)
import SwiftUI

/// Leave text editing, shortcuts and candidate navigation to the native field editor.
struct CommandQueryField: NSViewRepresentable {
    @Binding var text: String
    var session: CommandSession? = nil
    let handle: (KeyEquivalent) -> Void

    final class Field: NSTextField, NSTextFieldDelegate {
        var source: CommandQueryField?

        private var monitor: Any?

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewDidMoveToWindow() {
            stop()
            super.viewDidMoveToWindow()
            // The hosting view attaches this field after the panel becomes key.
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, event.window === window, window.isKeyWindow,
                      let editor = currentEditor() as? NSTextView, !editor.hasMarkedText(),
                      let session = source?.session else { return event }
                let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
                switch (event.keyCode, flags) {
                case (49, []):
                    if event.isARepeat && session.previewing { return nil }
                    return session.togglePreview() ? nil : event
                case (36, .command), (76, .command):
                    if !event.isARepeat { session.run(.newTab) }
                case (36, .option), (76, .option):
                    if !event.isARepeat { session.run(.otherPane) }
                default:
                    guard event.charactersIgnoringModifiers?.lowercased() == "c",
                          flags == .command || flags == [.command, .option],
                          editor.selectedRange().length == 0, session.selected?.reference != nil else { return event }
                    if !event.isARepeat { session.run(flags == .command ? .copy : .copyPath) }
                }
                return nil
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, window.isKeyWindow, source != nil else { return }
                window.makeFirstResponder(self)
                selectText(nil)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            source?.text = stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let source, !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): source.handle(.return)
            case #selector(NSResponder.cancelOperation(_:)): source.handle(.escape)
            case #selector(NSResponder.moveUp(_:)): source.handle(.upArrow)
            case #selector(NSResponder.moveDown(_:)): source.handle(.downArrow)
            default: return false
            }
            return true
        }
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = field
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: 23)
        field.placeholderString = "搜索文件或命令"
        field.setAccessibilityIdentifier("commandQuery")
        field.setAccessibilityLabel("搜索文件或命令")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.source = self
        guard field.stringValue != text else { return }
        field.stringValue = text
        field.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            editor.string = text
            editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
        }
    }

    static func dismantleNSView(_ field: Field, coordinator: ()) {
        field.stop()
        field.source = nil
    }
}
#endif
