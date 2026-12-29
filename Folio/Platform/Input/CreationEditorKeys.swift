#if os(macOS)
import AppKit
import SwiftUI

/// Keep Select All and Space in the active naming sheet's field editor.
/// Otherwise the gallery can select files or present Quick Look while typing.
struct CreationEditorKeys: NSViewRepresentable {
    final class Coordinator {
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, window.isKeyWindow, event.window === window,
                  let editor = window.firstResponder as? NSTextView, editor.isEditable
            else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == .command, event.charactersIgnoringModifiers == "a" {
                editor.selectAll(nil)
                return nil
            }
            if modifiers.isEmpty, event.charactersIgnoringModifiers == " " {
                editor.keyDown(with: event)
                return nil
            }
            return event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
#endif
