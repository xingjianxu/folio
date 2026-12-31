#if os(macOS)
import SwiftUI

/// Leave text editing, shortcuts and candidate navigation to the native field editor.
struct CommandQueryField: NSViewRepresentable {
    @Binding var text: String
    let handle: (KeyEquivalent) -> Void

    final class Field: NSTextField, NSTextFieldDelegate {
        var source: CommandQueryField?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The hosting view attaches this field after the panel becomes key.
            guard window != nil else { return }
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
        field.source = nil
    }
}
#endif
