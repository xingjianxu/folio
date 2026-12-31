#if os(macOS)
import SwiftUI
import Carbon.HIToolbox

extension BrowserState {
    @MainActor func reservesSpace(_ key: KeyboardShortcut) -> Bool {
        if let archive { return archive.list.reservesSpace(key) }
        return key == KeyboardShortcut(.space, modifiers: []) &&
            (selectionMode == .professional || (!filterQuery.isEmpty && filterOptions.acceptsSpaces))
    }
}

/// Keep partial chords local to their window. Native menu equivalents still go to AppKit.
struct ShortcutInput: NSViewRepresentable {
    let commands: CommandContext
    let profile: SettingsProfile
    @FocusedValue(\.browserCommandFocus) private var focus

    init(commands: CommandContext, profile: SettingsProfile) {
        self.commands = commands
        self.profile = profile
    }

    static func protectsInput(in window: NSWindow) -> Bool {
        let responder = window.firstResponder
        return responder is NSText || responder is NSTextField || responder is TerminalScreen
            || (responder as? NSTextInputClient)?.hasMarkedText() == true
            || BrowserFilterInput.isComposing(in: responder)
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak host] event in
            guard let host,
                  let window = host.window, window.isKeyWindow, event.window === window else {
                return event
            }
            guard event.type == .keyDown else {
                host.cancel()
                return event
            }
            let key = event.shortcut
            let terminalDefaultKey = event.terminalDefaultShortcut
            guard key != nil || terminalDefaultKey != nil else {
                host.cancel()
                return event
            }
            if host.receive(key, terminalDefaultKey: terminalDefaultKey, repeated: event.isARepeat) { return nil }
            // Even when the tab command is disabled or unbound, never let
            // AppKit reinterpret the browser's ⌘W as performClose:.
            if key == KeyboardShortcut("w") || key == KeyboardShortcut("w", modifiers: [.command, .shift]) {
                return nil
            }
            return event
        }
        let center = NotificationCenter.default
        center.addObserver(host, selector: #selector(Host.resigning), name: NSApplication.willResignActiveNotification,
                           object: nil)
        center.addObserver(host, selector: #selector(Host.returning), name: NSApplication.didBecomeActiveNotification,
                           object: nil)
        center.addObserver(host, selector: #selector(Host.cancel), name: NSWindow.didResignKeyNotification,
                           object: nil)
        center.addObserver(host, selector: #selector(Host.becameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        if host.source?.profile != profile {
            host.returning()
            host.resolver = ShortcutResolver(profile: profile)
        }
        if host.source?.focus != focus || host.source?.commands.browser !== commands.browser { host.cancel() }
        host.source = self
        if host.window?.isKeyWindow == true { Host.lastBrowser = host }
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        NotificationCenter.default.removeObserver(host)
        if let monitor = host.monitor { NSEvent.removeMonitor(monitor) }
        host.returning()
    }

    final class Host: NSView {
        static weak var lastBrowser: Host?
        @objc func becameKey(_ note: Notification) {
            if let window, note.object as? NSWindow === window { Self.lastBrowser = self }
        }
        var monitor: Any?
        var source: ShortcutInput?
        var resolver: ShortcutResolver?
        private var hotKey: EventHotKeyRef?
        private var handler: EventHandlerRef?

        @objc func cancel() { resolver?.cancel() }

        private var acceptsKeys: Bool {
            guard let window, let source, window.attachedSheet == nil, !window.isSheet,
                  !ShortcutInput.protectsInput(in: window), (source.focus ?? .browser) == .browser else { return false }
            return source.commands.acceptsCommands || source.commands.browser.archive != nil
        }

        var menuShortcuts: MenuShortcuts? {
            guard let source, window?.isKeyWindow == true, acceptsKeys else { return nil }
            return MenuShortcuts(context: source.commands, profile: source.profile)
        }

        func receive(_ key: KeyboardShortcut?, terminalDefaultKey: KeyboardShortcut? = nil, repeated: Bool = false) -> Bool {
            if let window, let source, window.attachedSheet == nil, !window.isSheet,
               let terminal = window.firstResponder as? TerminalScreen {
                var context = source.commands
                context.focus = .terminal
                return resolver?.handle(key, terminalDefaultKey: terminalDefaultKey, in: context,
                                        composing: terminal.hasMarkedText(), repeated: repeated) == true
            }
            guard acceptsKeys, let source else {
                cancel()
                return false
            }
            if let key, source.commands.browser.reservesSpace(key) {
                cancel()
                return false
            }
            if repeated && resolver?.bindings.contains(where: {
                $0.matchesSingle(key, terminalDefaultKey: terminalDefaultKey) && $0.matches(source.commands)
            }) == true {
                return true
            }
            return resolver?.handle(key, terminalDefaultKey: terminalDefaultKey, in: source.commands, repeated: repeated) == true
        }

        // Only the last key browser window can own the opt-in system shortcut.
        // Release it on activation so an editor, terminal or marked input owns every keystroke.
        @objc func resigning() {
            cancel()
            // The command panel temporarily takes key status from its browser.
            guard let window,
                  window.isKeyWindow || (source?.commands.presentation?.showsCenter == true && NSApp.keyWindow?.parent === window),
                  acceptsKeys, source?.commands.browser.selectionMode != .professional,
                  hotKey == nil,
                  resolver?.bindings.contains(.systemCenter) == true else { return }
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let target = GetApplicationEventTarget()
            let status = InstallEventHandler(target, { _, event, pointer in
                guard let pointer, let event else { return OSStatus(eventNotHandledErr) }
                var identifier = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                      identifier.signature == 0x464F4C49, identifier.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                MainActor.assumeIsolated {
                    Unmanaged<Host>.fromOpaque(pointer).takeUnretainedValue().openCenter()
                }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return }
            hotKey = SystemShortcut.registerCenter()
            if hotKey == nil { returning() }
        }

        @objc func returning() {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            if let handler { RemoveEventHandler(handler) }
            hotKey = nil
            handler = nil
        }

        private func openCenter() {
            guard hotKey != nil, let window, receive(ShortcutBinding.systemCenter.keys[0]) else { return }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }
}

extension NSEvent {
    // Layout translation strips function-key identities. Resolve them before unshifting punctuation.
    private static let specialKeys: [Int: KeyEquivalent] = {
        var result: [Int: KeyEquivalent] = [
            kVK_Return: .return, kVK_Tab: .tab, kVK_Space: .space, kVK_Delete: .delete, kVK_ForwardDelete: .deleteForward, kVK_LeftArrow: .leftArrow,
            kVK_RightArrow: .rightArrow, kVK_DownArrow: .downArrow, kVK_UpArrow: .upArrow
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, code) in functionKeys.enumerated() {
            result[code] = KeyEquivalent(Character(UnicodeScalar(0xF704 + index)!))
        }
        return result
    }()

    var terminalDefaultShortcut: KeyboardShortcut? {
        guard keyCode == kVK_ANSI_Grave, !modifierFlags.contains(.function) else { return nil }
        let key = KeyboardShortcut("`", modifiers: shortcutModifiers)
        return ShortcutPreset.terminal.contains { $0.keys.first == key } ? key : nil
    }

    var shortcut: KeyboardShortcut? {
        let key: Character
        if let special = Self.specialKeys[Int(keyCode)] {
            key = special.character
        } else if modifierFlags.contains(.function) {
            return nil
        } else if let c = characters(byApplyingModifiers: [])?.lowercased().first ??
                    charactersIgnoringModifiers?.lowercased().first {
            key = c
        } else { return nil }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: shortcutModifiers)
    }

    private var shortcutModifiers: SwiftUI.EventModifiers {
        var modifiers: SwiftUI.EventModifiers = []
        if modifierFlags.contains(.command) { modifiers.insert(.command) }
        if modifierFlags.contains(.control) { modifiers.insert(.control) }
        if modifierFlags.contains(.option) { modifiers.insert(.option) }
        if modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        return modifiers
    }
}
#endif
