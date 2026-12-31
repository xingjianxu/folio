import SwiftUI

/// Each binding names one existing action. A second binding can name the same action.
struct ShortcutBinding: Equatable {
    enum Scope: String { case browser, file, directory, system }

    let command: BrowserCommand
    let keys: [KeyboardShortcut]
    let scope: Scope

    init(_ command: BrowserCommand, _ keys: [KeyboardShortcut], scope: Scope = .browser) {
        self.command = command
        self.keys = keys
        self.scope = scope
    }

    static let systemCenter = Self(.commandCenter, [.init("k", modifiers: [.control, .option, .command])],
                                   scope: .system)

    var isDefaultTerminal: Bool { ShortcutPreset.terminal.contains(self) }

    func matchesSingle(_ key: KeyboardShortcut?, terminalDefaultKey: KeyboardShortcut?) -> Bool {
        keys.count == 1 && keys[0] == (isDefaultTerminal ? terminalDefaultKey : key)
    }

    // Never take plain text, multi-stroke input or shell control keys such as ^C.
    var isTerminalShortcut: Bool {
        guard scope == .browser, keys.count == 1,
              command == .window(.terminal) || command == .window(.newTerminal) else { return false }
        return keys[0].modifiers.contains(.command) || ShortcutPreset.terminal.contains { $0.keys == keys }
    }

    @MainActor
    func supportsMode(in browser: BrowserState) -> Bool {
        browser.selectionMode != .professional || isTerminalShortcut ||
            (scope != .system && keys.count == 1 && keys[0].modifiers.contains(.command))
    }

    func conflicts(with other: Self) -> Bool {
        // File and directory focus are disjoint. A system key also applies in the browser.
        if (scope == .file && other.scope == .directory) || (scope == .directory && other.scope == .file) {
            return false
        }
        return keys.starts(with: other.keys) || other.keys.starts(with: keys)
    }

    @MainActor
    func matches(_ context: CommandContext) -> Bool {
        switch scope {
        case .browser, .system: true
        case .file: context.displayedList.focusedItem.map { $0.kind != .directory } ?? false
        case .directory: context.displayedList.focusedItem?.kind == .directory
        }
    }
}

extension CommandContext {
    var allowsShortcutInput: Bool {
        (focus == .browser || focus == .terminal) && presentation?.showsCenter != true &&
            presentation?.search == nil && spaces?.edit == nil
    }
}

@MainActor
final class ShortcutResolver {
    enum Issue: Error, Equatable {
        case empty
        case forbiddenSystemAction
        case conflict(ShortcutBinding)
    }

    private(set) var bindings: [ShortcutBinding] = []
    private let timeout: Duration
    private var prefix: [KeyboardShortcut] = []
    private var deadline: ContinuousClock.Instant?
    private weak var owner: BrowserState?
    private var item: BrowserItem.ID?
    private var location: BrowserLocation?
    private var selection: Set<BrowserItem.ID> = []
    private weak var target: BrowserState?

    init(profile: SettingsProfile) {
        guard case let .integer(milliseconds) = profile[.chordTimeout] else {
            preconditionFailure("Invalid shortcut timeout")
        }
        timeout = .milliseconds(milliseconds)
        bindings = profile.shortcuts
        if profile[.systemCommandCenter] == .flag(true) { bindings.append(.systemCenter) }
    }

    /// Reject ambiguous prefixes before they can shadow a menu or another action.
    func register(_ binding: ShortcutBinding) throws(Issue) {
        guard !binding.keys.isEmpty else { throw .empty }
        guard binding.scope != .system || binding == .systemCenter else { throw .forbiddenSystemAction }
        if let conflict = bindings.first(where: binding.conflicts) { throw .conflict(conflict) }
        bindings.append(binding)
    }

    func cancel() {
        prefix.removeAll()
        deadline = nil
        owner = nil
        item = nil
        location = nil
        selection = []
        target = nil
    }

    /// A monotonic deadline applies between strokes. No delayed action is ever scheduled.
    func handle(_ key: KeyboardShortcut, in context: CommandContext,
                composing: Bool = false, repeated: Bool = false,
                now: ContinuousClock.Instant = .now) -> Bool {
        handle(key, terminalDefaultKey: key, in: context, composing: composing, repeated: repeated, now: now)
    }

    func handle(_ key: KeyboardShortcut?, terminalDefaultKey: KeyboardShortcut?, in context: CommandContext,
                composing: Bool = false, repeated: Bool = false,
                now: ContinuousClock.Instant = .now) -> Bool {
        let browser = context.displayedList
        let professional = browser.selectionMode == .professional
        let terminalFocus = context.focus == .terminal
        guard !composing, context.allowsShortcutInput else {
            cancel()
            return false
        }
        if terminalFocus || (professional && key?.modifiers.contains(.command) != true) {
            cancel()
            guard let binding = bindings.first(where: {
                $0.matchesSingle(key, terminalDefaultKey: terminalDefaultKey) && $0.isTerminalShortcut
            }),
                  binding.command.isAvailable(in: context) else { return false }
            if !repeated { binding.command.perform(in: context) }
            return true
        }
        if !prefix.isEmpty, owner !== browser || item != browser.focusedID || location != browser.currentLocation ||
            selection != browser.selectedIDs || target !== context.target || deadline.map({ now >= $0 }) == true {
            cancel()
        }
        if !prefix.isEmpty && key?.key == .escape {
            cancel()
            return true
        }
        if repeated { return key.map { prefix.last == $0 } ?? false }
        func characterCandidates(for keys: [KeyboardShortcut]) -> [ShortcutBinding] {
            guard !keys.isEmpty else { return [] }
            return bindings.filter { $0.keys.starts(with: keys) && !$0.isDefaultTerminal && $0.matches(context) }
        }
        var next = key.map { prefix + [$0] } ?? []
        var candidates = characterCandidates(for: next)
        if candidates.isEmpty && !prefix.isEmpty {
            next = key.map { [$0] } ?? []
            candidates = characterCandidates(for: next)
        }
        // Keep an existing character binding or chord ahead of the physical default.
        if next.count <= 1, let terminalDefaultKey,
           let terminal = bindings.first(where: { $0.keys.first == terminalDefaultKey && $0.isDefaultTerminal }) {
            candidates.append(terminal)
        }
        cancel()
        guard let binding = candidates.first(where: { $0.command.isAvailable(in: context) }) else { return false }
        guard binding.supportsMode(in: browser) else { return false }
        if binding.isDefaultTerminal || binding.keys == next {
            binding.command.perform(in: context)
        } else {
            prefix = next
            owner = browser
            item = browser.focusedID
            location = browser.currentLocation
            selection = browser.selectedIDs
            target = context.target
            deadline = now.advanced(by: timeout)
        }
        return true
    }
}
