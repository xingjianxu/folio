#if os(macOS)
import SwiftUI
import Carbon.HIToolbox

@MainActor
enum SystemShortcut {
    static func registerCenter() -> EventHotKeyRef? {
        var hotKey: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x464F4C49, id: 1) // FOLI
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey | cmdKey),
                                         id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotKey)
        return status == noErr ? hotKey : nil
    }

    /// Probe only Folio's allowed, opt-in system action and immediately relinquish the key.
    static func centerAvailable() -> Bool {
        guard !occupied().contains(ShortcutBinding.systemCenter.keys[0]),
              let hotKey = registerCenter() else { return false }
        UnregisterEventHotKey(hotKey)
        return true
    }

    /// Decode enabled symbolic shortcuts against the current keyboard layout. No event is posted.
    static func occupied() -> [KeyboardShortcut] {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let items = array?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard item[kHISymbolicHotKeyEnabled] as? Bool == true,
                  let code = item[kHISymbolicHotKeyCode] as? UInt16, code < 128,
                  let mask = item[kHISymbolicHotKeyModifiers] as? Int,
                  // Globe-H and other Fn combinations do not reserve their unmodified letters.
                  mask & kEventKeyModifierFnMask == 0 else { return nil }
            var flags = NSEvent.ModifierFlags()
            if mask & cmdKey != 0 { flags.insert(.command) }
            if mask & optionKey != 0 { flags.insert(.option) }
            if mask & controlKey != 0 { flags.insert(.control) }
            if mask & shiftKey != 0 { flags.insert(.shift) }
            return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                    windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                    isARepeat: false, keyCode: code)?.shortcut
        }
    }
}

/// A local monitor runs only while the sheet is key and the user is explicitly recording.
struct ShortcutRecorder: NSViewRepresentable {
    let accept: (KeyboardShortcut) -> Void
    let finish: () -> Void

    final class Host: NSView {
        var monitor: Any?
        var recorder: ShortcutRecorder?
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak host] event in
            guard let host, let window = host.window, window.isKeyWindow, event.window === window,
                  let recorder = host.recorder else { return event }
            guard event.type == .keyDown else {
                if !host.bounds.contains(host.convert(event.locationInWindow, from: nil)) { recorder.finish() }
                return event
            }
            guard !event.isARepeat, let shortcut = event.shortcut else { return nil }
            if shortcut.key == .escape {
                recorder.finish()
            } else {
                recorder.accept(shortcut)
            }
            return nil
        }
        return host
    }

    func updateNSView(_ host: Host, context: Context) { host.recorder = self }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        if let monitor = host.monitor { NSEvent.removeMonitor(monitor) }
    }
}
#endif
