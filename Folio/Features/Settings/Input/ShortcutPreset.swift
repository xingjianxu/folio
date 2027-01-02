import SwiftUI

enum ShortcutPreset {
    // Standard Edit and Settings menu items keep their AppKit responder-chain semantics.
    static let native: [ShortcutBinding] = [
        (.clipboardCopy, "⌘C"), (.paste, "⌘V"), (.pasteAndVerify, "⇧⌘V"),
        (.moveHere, "⌥⌘V"), (.moveHereAndVerify, "⌥⇧⌘V"), (.settings, "⌘,")
    ].map { (action: WindowAction, key: String) in
        ShortcutBinding(.window(action), ShortcutNotation.parse(key)!, scope: .system)
    }

    static let terminal: [ShortcutBinding] = [
        .init(.window(.terminal), [KeyboardShortcut("`", modifiers: .control)]),
        .init(.window(.newTerminal), [KeyboardShortcut("`", modifiers: [.control, .shift])])
    ]

    static let rename = ShortcutBinding(.name(.rename), ShortcutNotation.parse("F2")!)

    static let favorite = ShortcutBinding(.window(.toggleFavorite), [.init("d")])

    static let newClipboardFile = ShortcutBinding(.name(.newClipboardFile), ShortcutNotation.parse("⌃⌘N")!)
    static let reopenClosedTab = ShortcutBinding(.window(.reopenClosedTab), [.init("t", modifiers: [.shift, .command])])
    static let closeWindow = ShortcutBinding(.window(.closeWindow), [.init("q")])
    static let closePane = ShortcutBinding(.window(.closePane), [.init("w", modifiers: [.shift, .command])])
    static let commandCenter = ShortcutBinding(.commandCenter, ShortcutNotation.parse("⇧⌘P")!)
    static let addRemoteStorage = ShortcutBinding(.window(.addRemoteStorage), ShortcutNotation.parse("⌘K")!)
    static let refresh = ShortcutBinding(.refresh, [.init("r")])
    static let migrated = [rename] + terminal + [favorite, newClipboardFile, reopenClosedTab,
                                                closeWindow, closePane, commandCenter, addRemoteStorage, refresh]

    static let defaults: [ShortcutBinding] = {
        let table: [(BrowserCommand, String)] = [
            (.window(.newWindow), "⌘N"),
            (.window(.newTab), "⌘T"), (.window(.closeTab), "⌘W"),
            (.window(.previousTab), "⇧⌘["), (.window(.nextTab), "⇧⌘]"),
            (.window(.view(.grid)), "⌘1"), (.window(.view(.list)), "⌘2"),
            (.window(.view(.columns)), "⌘3"), (.window(.view(.gallery)), "⌘4"),
            (.window(.sidebar), "⌥⌘S"), (.window(.inspector), "⌘I"),
            (.window(.preview), "Space"), (.window(.preview), "⌘Y"),
            (.window(.path), "⇧⌘G"), (.window(.path), "⌘L"),
            (.back, "⌘["), (.forward, "⌘]"), (.parent, "⌘↑"),
            (.open, "⌘O"), (.open, "⌘↓"),
            (.name(.newFolder), "⇧⌘N"), (.name(.newFile), "⌥⌘N"),
            (.delete, "⌘⌫"), (.window(.copyAs(.path)), "⌥⌘C"),
            (.selectAll, "⌘A"), (.clearSelection, "⌥⌘A"), (.selection(.invert), "⌃⌘I"),
            (.toggleHiddenItems, "⇧⌘."), (.fullSearch(""), "⌘F"),
            (.collect, "⇧⌘S"), (.shelfPopover, "⌥⌘B"), (.history, "⌃⌘Y"),
            (.transfer(.copy), "⌃⇧⌘C"), (.transfer(.move), "⌃⇧⌘M"),
            (.toggleSplit, "⌃⇧⌘D"), (.switchPane, "⌥⌘]"), (.reverseSort, "⌃⌘R")
        ]
        return table.map { ShortcutBinding($0.0, ShortcutNotation.parse($0.1)!) } + migrated
    }()
}

extension ShortcutBinding {
    // A legacy character from another layout may have no unambiguous physical key.
    // Keep the original binding editable and exportable without taking its chord prefix.
    var needsRecording: Bool { !keys.allSatisfy(PhysicalShortcut.supports) }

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
                 "⌘H", "⌥⌘H", "⌘M", "⌘,", "⌘Z", "⇧⌘Z", "⌘X", "⌘C", "⌘V", "⇧⌘V", "⌥⌘V", "⌥⇧⌘V":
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
        decode(fields)?.archiveRows
    }

    fileprivate static func decode(_ fields: [[String: String]]) -> DecodedShortcutRows? {
        guard fields.count <= 256 else { return nil }
        // Keep unrelated customizations when importing an older profile.
        // Never reinterpret closing a view as deleting a shared workspace.
        let replacements = [
            "window.newTask": "window.newSpace", "window.previousTask": "window.previousSpace",
            "window.nextTask": "window.nextSpace", "window.pinTask": "window.pinSpace",
            "window.taskGroup": "window.spaceGroup", "window.leaveTaskGroup": "window.leaveSpaceGroup",
            "window.createTaskGroup": "window.createSpaceGroup"
        ]
        var decoded = DecodedShortcutRows()
        for var field in fields {
            guard let id = field["action"] else { return nil }
            let retired = ["window.closeTask", "window.taskBar", "window.favorites", "toggleItemPin"].contains(id)
            // Validate legacy rows using the corresponding current command schema.
            switch id {
            case DecodedShortcutRows.directoryID, DecodedShortcutRows.selectionID:
                field["action"] = ShortcutPreset.favorite.fields["action"]
            default:
                field["action"] = retired ? "window.closeTab" : replacements[id] ?? id
            }
            guard let row = Self(fields: field) else { return nil }
            switch id {
            case DecodedShortcutRows.directoryID: decoded.directory.append(row)
            case DecodedShortcutRows.selectionID: decoded.selection.append(row)
            case _ where retired:
                guard valid([row]) else { return nil }
            default: decoded.current.append(row)
            }
        }
        guard valid(decoded.current + decoded.directory + decoded.selection) else { return nil }
        return decoded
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

/// Keep the old action identities until the archive or profile has resolved their priority.
private struct DecodedShortcutRows {
    static let directoryID = "window.favoriteDirectory"
    static let selectionID = "window.favoriteSelection"
    private static let selectionDefault = ShortcutBinding(.window(.toggleFavorite),
                                                          [.init("d", modifiers: [.shift, .command])])

    var current: [ShortcutBinding] = []
    var directory: [ShortcutBinding] = []
    var selection: [ShortcutBinding] = []

    var customSelection: [ShortcutBinding] { selection.filter { $0 != Self.selectionDefault } }

    var archiveRows: [ShortcutBinding] {
        let favorite = ShortcutPreset.favorite
        guard !current.contains(where: { $0.command == favorite.command }) else { return current }
        // An archive contains all active bindings. A missing directory row
        // means the old directory shortcut was unbound.
        if directory == [favorite], !customSelection.isEmpty {
            return current + customSelection
        }
        return current + directory
    }
}

extension SettingsProfile {
    var shortcutOverrides: ShortcutOverrides {
        guard case .shortcuts(let tables) = self[.shortcuts] else { return .init() }
        return tables
    }

    var shortcuts: [ShortcutBinding] { shortcutOverrides.activeRows }

    // Automatic bindings are effective defaults. Leave explicit rows as the
    // source of truth for settings, import/export and the assignment limit.
    func automaticPermanentDeleteShortcuts(occupied: [KeyboardShortcut]) -> [ShortcutBinding] {
        let overrides = shortcutOverrides
        guard !overrides.rows.contains(where: { $0.command == .permanentDelete }) else { return [] }
        var result: [ShortcutBinding] = []
        for binding in overrides.activeRows where binding.command == .delete {
            guard let last = binding.keys.last, !last.modifiers.contains(.shift) else { continue }
            let shifted = KeyboardShortcut(last.key, modifiers: last.modifiers.union(.shift))
            let keys = Array(binding.keys.dropLast()) + [shifted]
            let alternate = ShortcutBinding(.permanentDelete, keys, scope: binding.scope)
            guard ShortcutBinding.reserved(keys) == nil, !keys.contains(where: occupied.contains),
                  !overrides.rows.contains(where: alternate.conflicts),
                  !result.contains(where: alternate.conflicts) else { continue }
            result.append(alternate)
        }
        return result
    }

    func effectiveShortcuts(occupied: [KeyboardShortcut]) -> [ShortcutBinding] {
        shortcuts + automaticPermanentDeleteShortcuts(occupied: occupied)
    }

    func shortcut(for command: BrowserCommand) -> KeyboardShortcut? {
        shortcutOverrides.browserBindings[command]?.first {
            $0.keys.count == 1 && $0.keys[0].modifiers.contains(.command)
        }?.keys.first
    }

    func hint(_ title: String, for command: BrowserCommand) -> String {
        guard let row = shortcutOverrides.browserBindings[command]?.first else { return title }
        return "\(title)（\(row.keyTitle)）"
    }
}

/// Persist explicit removals as well as additions. Unassigned catalog entries
/// cost no storage. Never silently reintroduce a default that overlaps a user key.
struct ShortcutOverrides: Equatable {
    typealias Fields = [String: [[String: String]]]
    let removed: [ShortcutBinding]
    let added: [ShortcutBinding]

    // Resolve once per immutable profile value, preserving priority within each command.
    private static let defaults = Self(removed: [], added: [])
    let rows: [ShortcutBinding]
    fileprivate let activeRows: [ShortcutBinding]
    fileprivate let browserBindings: [BrowserCommand: [ShortcutBinding]]

    var isValid: Bool { ShortcutBinding.valid(rows) && ShortcutBinding.valid(removed) }
    var fields: Fields { ["removed": removed.map(\.fields), "added": added.map(\.fields)] }

    init() { self = Self.defaults }

    private init(removed: [ShortcutBinding], added: [ShortcutBinding]) {
        self.removed = removed
        self.added = added
        rows = ShortcutPreset.defaults.filter { !removed.contains($0) } + added
        activeRows = rows.filter { !$0.needsRecording }
        browserBindings = Dictionary(grouping: activeRows.filter { $0.scope == .browser }, by: \.command)
    }

    init(rows: [ShortcutBinding]) {
        self.init(removed: ShortcutPreset.defaults.filter { !rows.contains($0) },
                  added: rows.filter { !ShortcutPreset.defaults.contains($0) })
    }

    init?(fields: Fields) {
        guard fields.count == 2, let removals = fields["removed"], let additions = fields["added"],
              let decodedRemovals = ShortcutBinding.decode(removals), let decodedAdditions = ShortcutBinding.decode(additions)
        else { return nil }
        var removed = decodedRemovals.current
        var added = decodedAdditions.current
        let favorite = ShortcutPreset.favorite
        if !removed.contains(favorite), !added.contains(where: { $0.command == favorite.command }) {
            if decodedRemovals.directory.contains(favorite) {
                removed.append(favorite)
                added += decodedAdditions.directory
            } else if !decodedAdditions.directory.isEmpty {
                added += decodedAdditions.directory
            } else if !decodedAdditions.customSelection.isEmpty {
                removed.append(favorite)
                added += decodedAdditions.customSelection
            }
        }
        // A removed Return meant the user unbound or replaced Rename.
        let legacyRename = ShortcutBinding(.name(.rename), [.init(.return, modifiers: [])])
        if removed.contains(legacyRename) {
            removed.removeAll { $0 == legacyRename }
            if !removed.contains(ShortcutPreset.rename) { removed.append(ShortcutPreset.rename) }
        }
        let legacyCloseWindow = ShortcutBinding(ShortcutPreset.closeWindow.command, ShortcutPreset.closePane.keys)
        if removed.contains(legacyCloseWindow) {
            removed.removeAll { $0 == legacyCloseWindow }
            if !removed.contains(ShortcutPreset.closeWindow) { removed.append(ShortcutPreset.closeWindow) }
        }
        let legacyCommandCenter = ShortcutBinding(.commandCenter, ShortcutPreset.addRemoteStorage.keys)
        if removed.contains(legacyCommandCenter) {
            removed.removeAll { $0 == legacyCommandCenter }
            if !removed.contains(ShortcutPreset.commandCenter) { removed.append(ShortcutPreset.commandCenter) }
        }
        // Older profiles may already own a new default key (or its chord prefix).
        // Keep their explicit bindings and respect the 256-row limit.
        let candidates = ShortcutPreset.migrated.filter { !removed.contains($0) }
        removed += candidates.filter { added.contains(where: $0.conflicts) }
        var count = ShortcutPreset.defaults.filter { !removed.contains($0) }.count + added.count
        for binding in candidates.reversed() where count > 256 && !removed.contains(binding) {
            removed.append(binding)
            count -= 1
        }
        self.init(removed: removed, added: added)
        guard isValid else { return nil }
    }
}

struct ShortcutArchive: Identifiable {
    let id = UUID()
    let name: String
    let rows: [ShortcutBinding]

    static func export(_ profile: SettingsProfile) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "format": "folio-shortcuts", "version": 2, "bindings": profile.shortcutOverrides.rows.map(\.fields)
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
