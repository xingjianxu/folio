import AppKit
import Carbon.HIToolbox
import SwiftUI

struct SheetKeyInput: NSViewRepresentable {
    typealias Handler = @MainActor (NSWindow, NSEvent, NSEvent.ModifierFlags) -> NSEvent?
    let handle: Handler

    final class Coordinator {
        var monitor: Any?
        var handle: Handler
        init(_ handle: @escaping Handler) { self.handle = handle }
    }

    func makeCoordinator() -> Coordinator { Coordinator(handle) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, weak coordinator] event in
            guard let window = view?.window, window.isKeyWindow, event.window === window,
                  let coordinator else { return event }
            return coordinator.handle(window, event, event.modifierFlags.intersection([.command, .control, .option, .shift]))
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.handle = handle
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }

    // Keep Select All and Space in the active naming sheet's field editor.
    static var naming: Self {
        Self { window, event, modifiers in
            guard let editor = window.firstResponder as? NSTextView, editor.isEditable else { return event }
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
    }

    // A document modal sheet disables Quit in the app menu.
    static func image(_ activity: ImageEditActivity) -> Self {
        Self { _, event, modifiers in
            guard modifiers == .command,
                  event.charactersIgnoringModifiers == "q" || event.charactersIgnoringModifiers == "w",
                  activity.crop.changed || activity.saving else { return event }
            if !activity.saving { activity.confirmClose = true }
            return nil
        }
    }

    static func preview(close: @escaping () -> Void) -> Self {
        Self { window, event, modifiers in
            guard Int(event.keyCode) == kVK_Space, modifiers.isEmpty,
                  !(window.firstResponder is NSTextView) else { return event }
            if !event.isARepeat { close() }
            return nil
        }
    }
}
