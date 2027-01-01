import SwiftUI

enum MenuShortcut: Equatable {
    case single(KeyboardShortcut)
    case sequence(String)

    var title: String {
        switch self {
        case .single(let key): ShortcutNotation.title(key)
        case .sequence(let keys): keys
        }
    }
}

/// Take a snapshot when the menu opens. Looking up a hint must neither send
/// a key nor start a partial chord in the window's live resolver.
@MainActor
struct MenuShortcuts {
    let context: CommandContext
    private let bindings: [ShortcutBinding]

    static var current: Self? { ShortcutInput.Host.lastBrowser?.menuShortcuts }

    init?(context: CommandContext, profile: SettingsProfile, showHints: Bool? = nil,
          occupied: [KeyboardShortcut] = SystemShortcut.occupied()) {
        guard showHints ?? (profile[.menuShortcuts] == .flag(true)), context.focus == .browser,
              context.allowsShortcutInput, context.acceptsCommands || context.browser.archive != nil else { return nil }
        self.context = context
        bindings = profile.effectiveShortcuts(occupied: occupied).filter { binding in
            binding.matches(context) && binding.supportsMode(in: context.browser)
        }
    }

    func hint(for command: BrowserCommand) -> MenuShortcut? {
        hint(forAny: [command])
    }

    func hint(forAny commands: [BrowserCommand]) -> MenuShortcut? {
        var sequence: ShortcutBinding?
        for binding in bindings where commands.contains(binding.command) {
            guard !binding.keys.contains(where: context.browser.reservesSpace),
                  binding.command.isAvailable(in: context) else { continue }
            if binding.keys.count == 1 { return .single(binding.keys[0]) }
            if sequence == nil { sequence = binding }
        }
        return sequence.map { .sequence($0.keyTitle) }
    }

    /// A view's onKeyPress runs only if the window hasn't consumed the key.
    func allowsLocalKey(_ key: KeyboardShortcut) -> Bool {
        // A later reserved space can prevent a chord from finishing without
        // preventing the resolver from taking its first stroke.
        context.browser.reservesSpace(key) ||
            !bindings.contains { $0.keys.first == key && $0.command.isAvailable(in: context) }
    }
}

extension String {
    func menuTitle(with hint: MenuShortcut?) -> String {
        if case .sequence(let keys) = hint { return self + "（" + keys + "）" }
        return self
    }
}

extension View {
    @ViewBuilder func menuShortcut(_ hint: MenuShortcut?) -> some View {
        if case .single(let key) = hint {
            keyboardShortcut(key)
        } else {
            self
        }
    }
}

extension NSMenuItem {
    /// The modifier mask drives native menu tracking. The shortcut shown in
    /// the title remains independent of that mask and is handled by the window.
    func useShiftAlternate(after normal: NSMenuItem) {
        isAlternate = true
        normal.keyEquivalentModifierMask = []
        keyEquivalentModifierMask = .shift
    }

    func applyShortcut(_ hint: MenuShortcut?) {
        guard isEnabled, let hint else { return }
        switch hint {
        case let .single(key):
            // AppKit uses different characters for the two delete keys than keyDown.
            switch key.key {
            case .delete: keyEquivalent = "\u{8}"
            case .deleteForward: keyEquivalent = "\u{7f}"
            default: keyEquivalent = String(key.key.character)
            }
            var flags: NSEvent.ModifierFlags = []
            if key.modifiers.contains(.command) { flags.insert(.command) }
            if key.modifiers.contains(.option) { flags.insert(.option) }
            if key.modifiers.contains(.control) { flags.insert(.control) }
            if key.modifiers.contains(.shift) { flags.insert(.shift) }
            keyEquivalentModifierMask = flags
        case .sequence:
            title = title.menuTitle(with: hint)
        }
    }
}
