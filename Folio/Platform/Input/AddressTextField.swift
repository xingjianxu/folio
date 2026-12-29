#if os(macOS)
import SwiftUI

/// Toolbar items have their own hosting view. Request the window's field editor
/// after attachment, when the item can actually become first responder.
struct AddressTextField: NSViewRepresentable {
    let edit: PathEdit
    let submit: () -> Void
    let cancel: () -> Void
    let dismiss: () -> Void
    let complete: () -> Bool

    final class Field: NSTextField, NSTextFieldDelegate {
        var source: AddressTextField?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, source != nil else { return }
                window.makeFirstResponder(self)
                selectText(nil)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            source?.edit.draft = stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            // A click in the list should keep its new focus. Escape explicitly
            // returns focus to the list through the cancel action instead.
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, currentEditor() == nil else { return }
                source?.dismiss()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let source, !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): source.submit()
            case #selector(NSResponder.cancelOperation(_:)): source.cancel()
            case #selector(NSResponder.insertTab(_:)): return source.complete()
            default: return false
            }
            return true
        }
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: 14)
        field.setAccessibilityIdentifier("pathEditor")
        field.setAccessibilityLabel("编辑路径")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = field
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.source = self
        field.placeholderString = edit.placeholder
        guard field.stringValue != edit.draft else { return }
        field.stringValue = edit.draft
        if let editor = field.currentEditor() {
            editor.string = edit.draft
            editor.selectedRange = NSRange(location: edit.draft.utf16.count, length: 0)
        }
    }

    static func dismantleNSView(_ field: Field, coordinator: ()) {
        field.source = nil
    }
}
#endif
