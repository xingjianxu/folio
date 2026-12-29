#if os(macOS)
import SwiftUI
import AppKit
import Carbon.HIToolbox

/// The default activation action of a focused sheet can consume Space before onKeyPress.
struct PreviewKeyInput: NSViewRepresentable {
    let close: () -> Void

    final class Coordinator {
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, window.isKeyWindow, event.window === window,
                  Int(event.keyCode) == kVK_Space,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  !(window.firstResponder is NSTextView) else { return event }
            if !event.isARepeat { close() }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
#endif
