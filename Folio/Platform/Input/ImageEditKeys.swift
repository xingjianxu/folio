import SwiftUI

/// AppKit disables the application's Quit menu item in a document modal sheet.
/// Keep command-Q and command-W available for resolving pending image edits.
struct ImageEditKeys: NSViewRepresentable {
    let activity: ImageEditActivity

    final class Coordinator {
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, window.isKeyWindow, event.window === window,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                  event.charactersIgnoringModifiers == "q" || event.charactersIgnoringModifiers == "w",
                  activity.crop.changed || activity.saving else { return event }
            if !activity.saving { activity.confirmClose = true }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
