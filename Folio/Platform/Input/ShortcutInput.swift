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

extension NSEvent {
    // AppKit may interpret a different physical key as ⌘W on another layout.
    // Consult its character only to prevent performClose: after an unhandled event.
    var wouldCloseBrowserWindow: Bool {
        let flags = modifierFlags.intersection([.command, .option, .control, .function])
        return flags == .command && (keyCode == kVK_ANSI_W || charactersIgnoringModifiers?.lowercased() == "w")
    }

    // The menu displays the current window binding. Unhandled logical matches must
    // not bypass the resolver's physical keys or its command availability checks.
    func wouldTriggerCloseWindowMenu(_ binding: KeyboardShortcut?) -> Bool {
        guard let binding, !modifierFlags.contains(.function),
              charactersIgnoringModifiers?.lowercased() == String(binding.key.character).lowercased() else { return false }
        return PhysicalShortcut.modifiers(in: modifierFlags) == binding.modifiers
    }
}

extension CommandContext {
    // These menu bindings are reserved, so they never participate in configurable sequences.
    func handleMenuShortcut(_ key: KeyboardShortcut, repeated: Bool) -> Bool {
        guard focus == .browser, allowsShortcutInput else { return false }
        if let binding = ShortcutPreset.native.first(where: { $0.keys == [key] }),
           case let .window(action, _) = binding.command {
            if repeated { return true }
            if action == .settings {
                guard let window else { return false }
                window.present(.settings)
                return true
            }
            return action.sendClipboardAction()
        }
        if key.modifiers == [.control, .command], acceptsCommands, let spaces {
            let title = ShortcutNotation.title(key)
            guard SpaceConfiguration.shortcuts.contains(title),
                  let space = spaces.store.spaces.first(where: { $0.effectiveShortcut == title }) else { return false }
            if !repeated, space.id != spaces.session.space.id {
                BrowserCommand.activateSpace(space.id).perform(in: self)
            }
            return true
        }
        return false
    }
}

/// Keep partial chords local to their window. Leave editing and marked text to the first responder.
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
            if let key = event.shortcut {
                if host.receive(key, repeated: event.isARepeat) { return nil }
            } else {
                host.cancel()
            }
            let closeWindow = host.source?.profile.shortcut(for: .window(.closeWindow))
            return event.wouldCloseBrowserWindow || event.wouldTriggerCloseWindowMenu(closeWindow) ? nil : event
        }
        let center = NotificationCenter.default
        center.addObserver(host, selector: #selector(Host.resigning), name: NSApplication.willResignActiveNotification,
                           object: nil)
        center.addObserver(host, selector: #selector(Host.becameActive), name: NSApplication.didBecomeActiveNotification,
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
        private var hotKey: SystemShortcut.Registration?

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

        func receive(_ key: KeyboardShortcut, repeated: Bool = false) -> Bool {
            if let window, let source, window.attachedSheet == nil, !window.isSheet,
               let terminal = window.firstResponder as? TerminalScreen {
                var context = source.commands
                context.focus = .terminal
                return resolver?.handle(key, in: context, composing: terminal.hasMarkedText(), repeated: repeated) == true
            }
            guard acceptsKeys, let source else {
                cancel()
                return false
            }
            if source.commands.browser.reservesSpace(key) {
                cancel()
                return false
            }
            if repeated && resolver?.bindings.contains(where: { $0.keys == [key] && $0.matches(source.commands) }) == true {
                return true
            }
            if resolver?.handle(key, in: source.commands, repeated: repeated) == true { return true }
            return source.commands.handleMenuShortcut(key, repeated: repeated)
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
            hotKey = SystemShortcut.Registration(.center) { [weak self] in self?.openCenter() }
        }

        @objc func becameActive() {
            returning()
            if let source { resolver = ShortcutResolver(profile: source.profile) }
        }

        func returning() {
            hotKey?.stop()
            hotKey = nil
        }

        private func openCenter() {
            guard hotKey != nil, let window, receive(ShortcutBinding.systemCenter.keys[0]) else { return }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }
}

#endif
