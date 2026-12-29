import SwiftUI

enum ShortcutPreset {
    // Standard Edit and Settings menu items keep their AppKit responder-chain semantics.
    static let native: [ShortcutBinding] = [
        (.clipboardCopy, "⌘C"), (.paste, "⌘V"), (.moveHere, "⌥⌘V"), (.settings, "⌘,")
    ].map { (action: WindowAction, key: String) in
        ShortcutBinding(.window(action), ShortcutNotation.parse(key)!, scope: .system)
    }

    static let terminal: [ShortcutBinding] = [
        .init(.window(.terminal), [KeyboardShortcut("`", modifiers: .control)]),
        .init(.window(.newTerminal), [KeyboardShortcut("`", modifiers: [.control, .shift])])
    ]

    static let itemPin = ShortcutBinding(.toggleItemPin, [.init("p", modifiers: [.option, .command])])

    static let defaults: [ShortcutBinding] = {
        let table: [(BrowserCommand, String)] = [
            (.window(.newWindow), "⌘N"), (.window(.closeWindow), "⇧⌘W"),
            (.window(.newTab), "⌘T"), (.window(.closeTab), "⌘W"),
            (.window(.previousTab), "⇧⌘["), (.window(.nextTab), "⇧⌘]"),
            (.window(.view(.grid)), "⌘1"), (.window(.view(.list)), "⌘2"),
            (.window(.view(.columns)), "⌘3"), (.window(.view(.gallery)), "⌘4"),
            (.window(.sidebar), "⌥⌘S"), (.window(.inspector), "⌘I"),
            (.window(.preview), "Space"), (.window(.preview), "⌘Y"),
            (.window(.path), "⇧⌘G"), (.window(.path), "⌘L"),
            (.back, "⌘["), (.forward, "⌘]"), (.parent, "⌘↑"),
            (.open, "⌘O"), (.open, "⌘↓"), (.name(.rename), "↩"),
            (.name(.newFolder), "⇧⌘N"), (.name(.newFile), "⌥⌘N"),
            (.delete, "⌘⌫"), (.window(.copyAs(.path)), "⌥⌘C"),
            (.selectAll, "⌘A"), (.clearSelection, "⌥⌘A"), (.selection(.invert), "⌃⌘I"),
            (.toggleHiddenItems, "⇧⌘."), (.commandCenter, "⌘K"), (.fullSearch(""), "⌘F"),
            (.collect, "⇧⌘S"), (.shelfPopover, "⌥⌘B"), (.history, "⌃⌘Y"),
            (.transfer(.copy), "⌃⇧⌘C"), (.transfer(.move), "⌃⇧⌘M"),
            (.toggleSplit, "⌃⇧⌘D"), (.switchPane, "⌥⌘]"), (.reverseSort, "⌃⌘R")
        ]
        return table.map { ShortcutBinding($0.0, ShortcutNotation.parse($0.1)!) } + terminal + [itemPin]
    }()
}

extension ShortcutBinding {
    var keyTitle: String { keys.map(ShortcutNotation.title).joined(separator: " ") }
    var title: String { command.result(in: nil).title }

    var scopeTitle: String {
        switch scope {
        case .browser: "浏览器"
        case .file: "文件"
        case .directory: "文件夹"
        case .system: "系统"
        }
    }

    static func reserved(_ keys: [KeyboardShortcut]) -> String? {
        for key in keys {
            let title = ShortcutNotation.title(key)
            if SpaceConfiguration.shortcuts.contains(title) { return "“\(title)”用于切换工作空间，请在工作空间中分配。" }
            switch title {
            case "⌘Space", "⌥⌘Space", "⌘⇥", "⇧⌘⇥", "⌃Space", "⌃⌥Space", "⇧⌘3", "⇧⌘4", "⇧⌘5",
                 "⌘Q", "⌘H", "⌥⌘H", "⌘M", "⌘,", "⌘Z", "⇧⌘Z", "⌘X", "⌘C", "⌘V", "⌥⌘V":
                return "“\(title)”已由系统或应用菜单占用，请换一个键位。"
            default: break
            }
        }
        if keys.first == systemCenter.keys.first { return "⌃⌥⌘K 仅供系统级命令中心使用。" }
        return nil
    }

    var fields: [String: String] {
        var result = ["action": ShortcutCatalog.byCommand[command.baseCommand]!.id,
                      "scope": scope.rawValue, "keys": keyTitle]
        result["target"] = command.targetID
        return result
    }

    init?(fields: [String: String]) {
        guard fields.keys.allSatisfy({ ["action", "scope", "keys", "target"].contains($0) }),
              let id = fields["action"], let base = ShortcutCatalog.byID[id],
              let command = base.targeting(fields["target"]),
              let scope = fields["scope"].flatMap(Scope.init(rawValue:)),
              let keys = fields["keys"].flatMap(ShortcutNotation.parse) else { return nil }
        self.init(command, keys, scope: scope)
    }

    static func validated(_ fields: [[String: String]]) -> [Self]? {
        guard fields.count <= 256 else { return nil }
        let rows = fields.compactMap(Self.init(fields:))
        guard rows.count == fields.count, valid(rows) else { return nil }
        return rows
    }

    static func valid(_ rows: [Self]) -> Bool {
        guard rows.count <= 256 else { return false }
        for (i, row) in rows.enumerated() {
            guard ShortcutCatalog.byCommand[row.command.baseCommand] != nil,
                  row.command.baseCommand.targeting(row.command.targetID) == row.command,
                  row.scope != .system, ShortcutNotation.parse(row.keyTitle) == row.keys,
                  reserved(row.keys) == nil, !rows.prefix(i).contains(where: row.conflicts) else { return false }
        }
        return true
    }
}

extension SettingsProfile {
    var shortcutOverrides: ShortcutOverrides {
        guard case .shortcuts(let tables) = self[.shortcuts] else { return .init() }
        return tables
    }

    var shortcuts: [ShortcutBinding] { shortcutOverrides.rows }

    func shortcut(for command: BrowserCommand) -> KeyboardShortcut? {
        shortcuts.first { $0.command == command && $0.scope == .browser && $0.keys.count == 1
            && $0.keys[0].modifiers.contains(.command) }?.keys.first
    }

    func hint(_ title: String, for command: BrowserCommand) -> String {
        guard let row = shortcuts.first(where: { $0.command == command && $0.scope == .browser }) else { return title }
        return "\(title)（\(row.keyTitle)）"
    }
}

/// Persist explicit removals as well as additions. Unassigned catalog entries
/// cost no storage. Never silently reintroduce a default that overlaps a user key.
struct ShortcutOverrides: Equatable {
    typealias Fields = [String: [[String: String]]]
    private(set) var removed: [ShortcutBinding] = []
    private(set) var added: [ShortcutBinding] = []

    var rows: [ShortcutBinding] {
        ShortcutPreset.defaults.filter { !removed.contains($0) } + added
    }

    var isValid: Bool { ShortcutBinding.valid(rows) && ShortcutBinding.valid(removed) }
    var fields: Fields { ["removed": removed.map(\.fields), "added": added.map(\.fields)] }

    init() {}

    init(rows: [ShortcutBinding]) {
        removed = ShortcutPreset.defaults.filter { !rows.contains($0) }
        added = rows.filter { !ShortcutPreset.defaults.contains($0) }
    }

    init?(fields: Fields) {
        guard fields.count == 2, let removals = fields["removed"], let additions = fields["added"],
              let removed = ShortcutBinding.validated(removals), let added = ShortcutBinding.validated(additions)
        else { return nil }
        self.removed = removed
        self.added = added
        // Older profiles may already own a new default key (or its chord prefix).
        // Keep their explicit bindings and respect the 256-row limit.
        let candidates = (ShortcutPreset.terminal + [ShortcutPreset.itemPin]).filter { !removed.contains($0) }
        self.removed += candidates.filter { added.contains(where: $0.conflicts) }
        for binding in candidates.reversed() where rows.count > 256 && !self.removed.contains(binding) {
            self.removed.append(binding)
        }
        guard isValid else { return nil }
    }
}

struct ShortcutArchive: Identifiable {
    let id = UUID()
    let name: String
    let rows: [ShortcutBinding]

    static func export(_ profile: SettingsProfile) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "format": "folio-shortcuts", "version": 2, "bindings": profile.shortcuts.map(\.fields)
        ], options: [.sortedKeys, .prettyPrinted])
    }

    init(json: Data) throws {
        let root = try SettingsJSON.object(json)
        guard root["format"] as? String == "folio-shortcuts" else { throw SettingsError.invalid("format") }
        guard SettingsJSON.integer(root["version"]) == 2 else { throw SettingsError.unsupportedVersion }
        try SettingsJSON.checkKeys(root, allowed: ["format", "version", "bindings"], path: "$")
        guard let fields = root["bindings"] as? [[String: String]],
              let decoded = ShortcutBinding.validated(fields) else { throw SettingsError.invalid("bindings") }
        name = "macOS"
        rows = decoded
    }
}

struct ShortcutConflict: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
