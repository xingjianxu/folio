import SwiftUI

/// The editor and JSON share a compact, locale-independent notation. Spaces separate strokes.
enum ShortcutNotation {
    private static let modifiers: [(String, String, EventModifiers)] = [
        ("⌃", "ctrl+", .control), ("⌥", "opt+", .option), ("⇧", "shift+", .shift), ("⌘", "cmd+", .command)
    ]
    private static let special: [String: KeyEquivalent] = {
        var keys: [String: KeyEquivalent] = ["space": .space, "⇥": .tab, "⌫": .delete, "⌦": .deleteForward,
                                            "↑": .upArrow, "↓": .downArrow, "←": .leftArrow, "→": .rightArrow,
                                            "↩": .return]
        for n in 1...20 { keys["f\(n)"] = .init(Character(UnicodeScalar(0xF703 + n)!)) }
        return keys
    }()

    static func title(_ shortcut: KeyboardShortcut) -> String {
        let prefix = modifiers.filter { shortcut.modifiers.contains($0.2) }.map(\.0).joined()
        let name = special.first { $0.value == shortcut.key }?.key
        let key = name == "space" ? "Space" : (name ?? String(shortcut.key.character)).uppercased()
        return prefix + key
    }

    static func parse(_ text: String) -> [KeyboardShortcut]? {
        guard text.utf8.count <= 256 else { return nil }
        let parts = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard (1...4).contains(parts.count) else { return nil }
        var keys: [KeyboardShortcut] = []
        for var token in parts {
            var flags = EventModifiers()
            while let (symbol, alias, flag) = modifiers.first(where: { token.hasPrefix($0.0) || token.hasPrefix($0.1) }) {
                guard !flags.contains(flag) else { return nil }
                flags.insert(flag)
                token = token.dropFirst(token.hasPrefix(symbol) ? symbol.count : alias.count)
            }
            let key: KeyEquivalent
            if let known = special[String(token)] {
                key = known
            } else if token.count == 1, let c = token.first, c.isASCII, !c.isWhitespace,
                      c.asciiValue.map({ (33...126).contains($0) }) == true {
                key = .init(c)
            } else {
                return nil
            }
            keys.append(.init(key, modifiers: flags))
        }
        return keys
    }
}
