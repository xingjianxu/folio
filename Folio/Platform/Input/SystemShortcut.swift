#if os(macOS)
import SwiftUI
import Carbon.HIToolbox

@MainActor
enum SystemShortcut: UInt32 {
    case center = 1
    case windowVisibility = 2
    case windowVisibilityWithFunction = 3

    private static let signature: OSType = 0x464F4C49 // FOLI
    static let windowVisibilityKey = ShortcutNotation.parse("⌥F1")![0]

    private func register() -> EventHotKeyRef? {
        var hotKey: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: rawValue)
        let (key, modifiers) = switch self {
        case .center: (kVK_ANSI_K, controlKey | optionKey | cmdKey)
        case .windowVisibility: (kVK_F1, optionKey)
        case .windowVisibilityWithFunction: (kVK_F1, optionKey | kEventKeyModifierFnMask)
        }
        let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers),
                                         id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotKey)
        return status == noErr ? hotKey : nil
    }

    /// Probe only Folio's allowed, opt-in system action and immediately relinquish the key.
    static func centerAvailable() -> Bool {
        guard !occupied().contains(ShortcutBinding.systemCenter.keys[0]),
              let hotKey = Self.center.register() else { return false }
        UnregisterEventHotKey(hotKey)
        return true
    }

    @MainActor final class Registration {
        private let shortcut: SystemShortcut
        private let action: () -> Void
        private var hotKey: EventHotKeyRef?
        private var handler: EventHandlerRef?
        private var pressed = false

        init?(_ shortcut: SystemShortcut, action: @escaping () -> Void) {
            self.shortcut = shortcut
            self.action = action
            guard let hotKey = shortcut.register() else { return nil }
            self.hotKey = hotKey
            var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
            }
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
                guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
                return MainActor.assumeIsolated {
                    Unmanaged<Registration>.fromOpaque(pointer).takeUnretainedValue().handle(event)
                }
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
            if status != noErr {
                stop()
                return nil
            }
        }

        private func handle(_ event: EventRef) -> OSStatus {
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == SystemShortcut.signature, id.id == shortcut.rawValue else {
                return OSStatus(eventNotHandledErr)
            }
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                pressed = false
            } else if !pressed {
                pressed = true
                action()
            }
            return noErr
        }

        func stop() {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            if let handler { RemoveEventHandler(handler) }
            hotKey = nil
            handler = nil
        }
    }

    /// Decode enabled symbolic shortcuts using the same key codes as the recorder.
    static func occupied(withFunction: Bool = false) -> [KeyboardShortcut] {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let items = array?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard item[kHISymbolicHotKeyEnabled] as? Bool == true,
                  let code = item[kHISymbolicHotKeyCode] as? UInt16, code < 128,
                  let mask = item[kHISymbolicHotKeyModifiers] as? Int,
                  (mask & kEventKeyModifierFnMask != 0) == withFunction else { return nil }
            var flags = NSEvent.ModifierFlags()
            if mask & cmdKey != 0 { flags.insert(.command) }
            if mask & optionKey != 0 { flags.insert(.option) }
            if mask & controlKey != 0 { flags.insert(.control) }
            if mask & shiftKey != 0 { flags.insert(.shift) }
            return PhysicalShortcut.decode(code: code, flags: flags)
        }
    }
}

@MainActor @Observable
final class WindowVisibilityShortcut {
    static let shared = WindowVisibilityShortcut()
    private var registrations: [SystemShortcut.Registration] = []
    var isRegistered: Bool { !registrations.isEmpty }

    static func isRequested(in profile: SettingsProfile) -> Bool {
        profile[.systemWindowVisibility] == .flag(true) && !profile.shortcuts.contains {
            $0.keys.contains(SystemShortcut.windowVisibilityKey)
        }
    }

    func update(requested: Bool) {
        if requested {
            let key = SystemShortcut.windowVisibilityKey
            let toggle = MainWindowPolicy.shared.toggleVisibility
            guard registrations.isEmpty, !SystemShortcut.occupied().contains(key),
                  let shortcut = SystemShortcut.Registration(.windowVisibility, action: toggle) else { return }
            registrations = [shortcut]
            // Apple keyboards can require Fn to send F1 instead of the brightness key.
            if !SystemShortcut.occupied(withFunction: true).contains(key),
               let shortcutWithFunction = SystemShortcut.Registration(.windowVisibilityWithFunction, action: toggle) {
                registrations.append(shortcutWithFunction)
            }
        } else {
            registrations.forEach { $0.stop() }
            registrations.removeAll()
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
