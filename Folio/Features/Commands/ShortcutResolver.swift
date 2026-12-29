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
        case .file: context.browser.focusedItem.map { $0.kind != .directory } ?? false
        case .directory: context.browser.focusedItem?.kind == .directory
        }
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
        let browser = context.browser
        let professional = browser.selectionMode == .professional
        guard !composing, context.focus == .browser,
              !professional || key.modifiers.contains(.command),
              context.presentation?.showsCenter != true, context.presentation?.search == nil,
              context.spaces?.edit == nil else {
            cancel()
            return false
        }
        if !prefix.isEmpty, owner !== browser || item != browser.focusedID || location != browser.currentLocation ||
            selection != browser.selectedIDs || target !== context.target || deadline.map({ now >= $0 }) == true {
            cancel()
        }
        if !prefix.isEmpty && key.key == .escape {
            cancel()
            return true
        }
        if repeated { return prefix.last == key }
        var next = prefix + [key]
        var candidates = bindings.filter { $0.keys.starts(with: next) && $0.matches(context) }
        if candidates.isEmpty && !prefix.isEmpty {
            next = [key]
            candidates = bindings.filter { $0.keys.starts(with: next) && $0.matches(context) }
        }
        cancel()
        guard let binding = candidates.first(where: { $0.command.isAvailable(in: context) }) else { return false }
        if professional && (binding.scope == .system || binding.keys != [key]) { return false }
        if binding.keys == next {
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
