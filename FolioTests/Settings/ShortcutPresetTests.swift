import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ShortcutPresetTests {
    @Test func globalWindowShortcutDefaultsToOnAndPreservesCustomKeys() throws {
        var profile = SettingsProfile()
        #expect(WindowVisibilityShortcut.isRequested(in: profile))
        try profile.set(.flag(false), for: .systemWindowVisibility)
        #expect(!WindowVisibilityShortcut.isRequested(in: profile))
        try profile.set(.flag(true), for: .systemWindowVisibility)

        for input in ["opt+f1", "opt+f1 r", "cmd+j opt+f1"] {
            let keys = try #require(ShortcutNotation.parse(input))
            let existing = ShortcutBinding(.reverseSort, keys)
            let decoded = try #require(ShortcutOverrides(fields: ["added": [existing.fields], "removed": []]))
            try profile.set(.shortcuts(decoded), for: .shortcuts)
            #expect(profile.shortcuts.contains(existing))
            #expect(!WindowVisibilityShortcut.isRequested(in: profile))
        }
        try profile.set(.shortcuts(.init()), for: .shortcuts)
        #expect(WindowVisibilityShortcut.isRequested(in: profile))
    }

    @Test func permanentDeleteFollowsEffectiveDeleteBindingAndYieldsToExplicitShortcuts() throws {
        func keys(_ text: String) throws -> [KeyboardShortcut] {
            try #require(ShortcutNotation.parse(text))
        }
        var profile = SettingsProfile()
        let shiftedDefault = try keys("⇧⌘⌫")
        #expect(profile.automaticPermanentDeleteShortcuts(occupied: []).map(\.keys) == [shiftedDefault])
        #expect(profile.automaticPermanentDeleteShortcuts(occupied: shiftedDefault).isEmpty)

        let delete = ShortcutBinding(.delete, try keys("⌘J D"), scope: .file)
        let automatic = ShortcutBinding(.permanentDelete, try keys("⌘J ⇧D"), scope: .file)
        let custom = ShortcutBinding(.permanentDelete, try keys("⌃⌘⌫"))
        let collision = ShortcutBinding(.reverseSort, automatic.keys + [.init("g", modifiers: [])])
        let shifted = ShortcutBinding(.delete, try keys("⌘J ⇧D"))
        for rows in [[delete], [delete, collision], [delete, custom], [shifted], []] {
            try profile.set(.shortcuts(.init(rows: rows)), for: .shortcuts)
            let effective = ShortcutResolver(profile: profile, occupied: []).bindings
            #expect(effective == (rows == [delete] ? rows + [automatic] : rows))
            #expect(try ShortcutArchive(json: ShortcutArchive.export(profile)).rows == rows)
        }

        try profile.set(.shortcuts(.init(rows: [delete, custom])), for: .shortcuts)
        try profile.set(.shortcuts(.init(rows: profile.shortcuts.filter { $0.command != .permanentDelete })), for: .shortcuts)
        #expect(profile.automaticPermanentDeleteShortcuts(occupied: []) == [automatic])
    }

    @Test func reopenTabPreservesOccupiedKeysAndExplicitUnbinding() throws {
        let binding = ShortcutPreset.reopenClosedTab
        #expect(binding.keyTitle == "⇧⌘T")
        #expect(ShortcutCatalog.byID["window.reopenClosedTab"] == binding.command)
        #expect(SettingsProfile().shortcut(for: binding.command) == binding.keys.first)
        for keys in [binding.keys, binding.keys + [.init("r", modifiers: [])]] {
            let custom = ShortcutBinding(.reverseSort, keys)
            let decoded = try #require(ShortcutOverrides(fields: ["added": [custom.fields], "removed": []]))
            #expect(decoded.rows.contains(custom) && !decoded.rows.contains(binding))
            #expect(ShortcutOverrides(fields: decoded.fields) == decoded)
        }
        let unbound = try #require(ShortcutOverrides(fields: ["added": [], "removed": [binding.fields]]))
        #expect(!unbound.rows.contains(binding))
        let remapped = ShortcutBinding(binding.command, [.init("j", modifiers: [.control, .command])])
        var profile = SettingsProfile()
        try profile.set(.shortcuts(.init(rows: [remapped])), for: .shortcuts)
        #expect(profile.shortcut(for: binding.command) == remapped.keys.first)
        #expect(try ShortcutArchive(json: ShortcutArchive.export(profile)).rows == [remapped])
    }

    @Test func defaultsHaveDistinctBindingsAndRetainMenuEquivalents() throws {
        let store = SettingsStore(url: nil)
        let rows = store.active.shortcuts
        #expect(ShortcutBinding.valid(rows))
        #expect(Set(ShortcutCatalog.commands).count == ShortcutCatalog.entries.count)
        #expect(ShortcutCatalog.byID.count == ShortcutCatalog.commands.count)
        for entry in ShortcutCatalog.entries {
            let row = ShortcutBinding(entry.command, [.init("j")])
            #expect(ShortcutBinding(fields: row.fields) == row)
        }
        for (key, command) in [("⌘W", BrowserCommand.window(.closeTab)), ("⇧⌘W", .window(.closePane)),
                               ("⌘Q", .window(.closeWindow)),
                               ("⌘K", .window(.addRemoteStorage)), ("⇧⌘P", .commandCenter), ("⌘R", .refresh),
                               ("⌘2", .window(.view(.list))), ("⌘Y", .window(.preview)),
                               ("F2", .name(.rename)), ("⌘↓", .open)] {
            #expect(rows.first { $0.keyTitle == key }?.command == command)
        }
        #expect(!rows.contains { $0.keyTitle == "↩" })
        #expect(BrowserCommand.window(.collection).targeting("wrong") == nil)
        #expect(BrowserCommand.window(.space).targeting("Studio") == nil)
        #expect(BrowserCommand.open.targeting(UUID().uuidString) == nil)
        #expect(try ShortcutArchive(json: ShortcutArchive.export(store.active)).rows == rows)
    }

    @Test func refreshDefaultPreservesOccupiedKeysAndExplicitUnbinding() throws {
        let refresh = ShortcutPreset.refresh
        #expect(refresh.fields["action"] == "window.refresh")
        for keys in [refresh.keys, refresh.keys + [.init("j", modifiers: [])]] {
            let existing = ShortcutBinding(.reverseSort, keys)
            let restored = try #require(ShortcutOverrides(fields: ["added": [existing.fields], "removed": []]))
            #expect(restored.rows.contains(existing) && !restored.rows.contains(refresh))
            #expect(ShortcutOverrides(fields: restored.fields) == restored)
        }
        let unbound = try #require(ShortcutOverrides(fields: ["added": [], "removed": [refresh.fields]]))
        #expect(!unbound.rows.contains(refresh))
    }

    @Test func remoteStorageShortcutPreservesExistingBindingsAndCommandCenterUnbinding() throws {
        let add = ShortcutPreset.addRemoteStorage
        let center = ShortcutPreset.commandCenter
        let legacyCenter = ShortcutBinding(.commandCenter, add.keys)
        let reboundCenter = ShortcutBinding(.commandCenter, [.init("j", modifiers: [.option, .command])])
        for additions in [[], [reboundCenter], [center]] {
            let overrides = try #require(ShortcutOverrides(fields: [
                "removed": [legacyCenter.fields], "added": additions.map(\.fields)
            ]))
            #expect(overrides.rows.filter { $0.command == .commandCenter } == additions)
            #expect(overrides.rows.contains(add))
            #expect(ShortcutOverrides(fields: overrides.fields) == overrides)
        }
        for binding in [add, center] {
            let custom = ShortcutBinding(.reverseSort, binding.keys + [.init("g", modifiers: [])])
            let removals = binding == add ? [legacyCenter.fields] : []
            let overrides = try #require(ShortcutOverrides(fields: ["removed": removals, "added": [custom.fields]]))
            #expect(overrides.rows.contains(custom))
            #expect(!overrides.rows.contains(binding))
            #expect(ShortcutOverrides(fields: overrides.fields) == overrides)
        }
    }

    @Test func closeDefaultsPreserveLegacyUnbindingAndCustomKeys() throws {
        let pane = ShortcutPreset.closePane
        let window = ShortcutPreset.closeWindow
        let legacyWindow = ShortcutBinding(window.command, pane.keys)
        let customWindow = ShortcutBinding(window.command, [.init("j")])
        let customPane = ShortcutBinding(pane.command, [.init("k", modifiers: [.control, .command])])
        for additions in [[], [customWindow, customPane]] {
            let decoded = try #require(ShortcutOverrides(fields: [
                "removed": [legacyWindow.fields], "added": additions.map(\.fields)
            ]))
            #expect(!decoded.rows.contains(window))
            #expect(decoded.rows.contains(pane))
            #expect(additions.allSatisfy(decoded.rows.contains))
            #expect(ShortcutOverrides(fields: decoded.fields) == decoded)
        }
        for keys in [pane.keys, pane.keys + [.init("r", modifiers: [])]] {
            let existing = ShortcutBinding(.reverseSort, keys)
            let decoded = try #require(ShortcutOverrides(fields: ["removed": [], "added": [existing.fields]]))
            #expect(decoded.rows.contains(existing))
            #expect(!decoded.rows.contains(pane))
            #expect(decoded.rows.contains(window))
        }
        let alreadyBound = try #require(ShortcutOverrides(fields: [
            "removed": [legacyWindow.fields], "added": [pane.fields]
        ]))
        #expect(alreadyBound.rows.filter { $0 == pane }.count == 1)
    }

    @Test func retiredFavoritesPanelBindingPreservesTargetedFavoriteAndOtherShortcuts() throws {
        #expect(ShortcutCatalog.byID["window.favorites"] == nil)
        let favorite = ShortcutBinding(.window(.favorite, UUID().uuidString), [.init("j")])
        var retired = ["action": "window.favorites", "scope": "browser", "keys": "⌘R"]
        let additions = [retired, favorite.fields]
        let overrides = try #require(ShortcutOverrides(fields: ["removed": [], "added": additions]))
        #expect(overrides.rows == ShortcutPreset.defaults + [favorite])
        let archive = try JSONSerialization.data(withJSONObject: [
            "format": "folio-shortcuts", "version": 2, "bindings": additions
        ])
        #expect(try ShortcutArchive(json: archive).rows == [favorite])
        retired["target"] = UUID().uuidString
        #expect(ShortcutBinding.validated([retired]) == nil)
    }

    @Test func combinedFavoriteBindingMigratesLegacyOverridesAndArchives() throws {
        let defaultBinding = ShortcutPreset.favorite
        #expect(defaultBinding.keyTitle == "⌘D")
        let legacyDirectory = ["action": "window.favoriteDirectory", "scope": "browser", "keys": "⌘D"]
        let legacySelection = ["action": "window.favoriteSelection", "scope": "browser", "keys": "⇧⌘D"]
        let directoryRemap = legacyDirectory.merging(["keys": "⌘J"]) { _, new in new }
        let selectionRemap = legacySelection.merging(["keys": "⌥⌘R"]) { _, new in new }
        let other = ShortcutBinding(.reverseSort, [.init("k", modifiers: [.command, .shift])])
        func verify(_ removed: [[String: String]], _ added: [[String: String]], keys: [String]) throws {
            let overrides = try #require(ShortcutOverrides(fields: ["removed": removed, "added": added + [other.fields]]))
            #expect(overrides.rows.filter { $0.command == defaultBinding.command }.map(\.keyTitle) == keys)
            #expect(overrides.rows.contains(other))
            #expect(ShortcutOverrides(fields: overrides.fields) == overrides)
        }
        try verify([], [], keys: ["⌘D"])
        try verify([legacyDirectory], [], keys: [])
        try verify([legacyDirectory, legacySelection], [directoryRemap, selectionRemap], keys: ["⌘J"])
        try verify([legacySelection], [selectionRemap], keys: ["⌥⌘R"])
        try verify([], [directoryRemap], keys: ["⌘D", "⌘J"])
        try verify([legacyDirectory], [selectionRemap], keys: [])

        func verifyArchive(_ old: [[String: String]], _ keys: [String]) throws {
            let json = try JSONSerialization.data(withJSONObject: [
                "format": "folio-shortcuts", "version": 2, "bindings": old + [other.fields]
            ])
            let rows = try ShortcutArchive(json: json).rows
            #expect(rows.filter { $0.command == defaultBinding.command }.map(\.keyTitle) == keys)
            #expect(rows.contains(other))
        }
        try verifyArchive([legacyDirectory, legacySelection], ["⌘D"])
        try verifyArchive([directoryRemap, selectionRemap], ["⌘J"])
        try verifyArchive([legacyDirectory, selectionRemap], ["⌥⌘R"])
        try verifyArchive([legacySelection], [])
        try verifyArchive([selectionRemap], [])
        try verifyArchive([other.fields.merging(["keys": "⌘D"]) { _, new in new }, legacySelection], [])
    }

    @Test func renameDefaultRespectsPreviousRemovalsAndF2Bindings() throws {
        let old = ShortcutBinding(.name(.rename), [.init(.return, modifiers: [])])
        let custom = ShortcutBinding(.name(.rename), [.init("r")])
        let occupied = ShortcutBinding(.reverseSort, ShortcutPreset.rename.keys)
        for additions in [[], [custom], [occupied]] {
            let removed = additions == [occupied] ? [] : [old.fields]
            let decoded = try #require(ShortcutOverrides(fields: ["removed": removed, "added": additions.map(\.fields)]))
            #expect(!decoded.rows.contains(ShortcutPreset.rename))
            #expect(additions.allSatisfy(decoded.rows.contains))
            #expect(ShortcutOverrides(fields: decoded.fields) == decoded)
        }
    }

    @Test func menuKeysAndHintsKeepIndependentPrioritiesAcrossProfileChanges() throws {
        var profile = SettingsProfile()
        let original = profile
        #expect(original.hint("预览", for: .window(.preview)) == "预览（Space）")
        #expect(original.shortcut(for: .window(.preview)) == KeyboardShortcut("y"))

        let file = ShortcutBinding(.open, [.init("j")], scope: .file)
        let chord = ShortcutBinding(.open, try #require(ShortcutNotation.parse("⌥⌘J R")))
        let single = ShortcutBinding(.open, [.init("j", modifiers: [.control, .command])])
        let other = ShortcutBinding(.open, [.init("l")])
        let overrides = ShortcutOverrides(rows: [file, chord, single, other])
        let decoded = try #require(ShortcutOverrides(fields: overrides.fields))
        try profile.set(.shortcuts(decoded), for: .shortcuts)
        #expect(profile.hint("打开", for: .open) == "打开（⌥⌘J R）")
        #expect(profile.shortcut(for: .open) == single.keys.first)
        #expect(profile.shortcut(for: .window(.preview)) == nil)
        #expect(original.shortcut(for: .open) == KeyboardShortcut("o"))

        try profile.set(.shortcuts(.init(rows: [file])), for: .shortcuts)
        #expect(profile.hint("打开", for: .open) == "打开")
        #expect(profile.shortcut(for: .open) == nil)
        try profile.set(.shortcuts(.init()), for: .shortcuts)
        #expect(profile.shortcut(for: .open) == original.shortcut(for: .open))
    }

    @Test func editsSurviveSwitchRelaunchAndSinglePresetReset() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        let store = SettingsStore(url: url)
        let original = store.active.id
        var rows = store.active.shortcuts.filter { $0.keyTitle != "⌘W" }
        rows.append(.init(.window(.collection, "host:local:\(UUID()):id"), [.init("j")]))
        try store.update([.shortcuts: .shortcuts(.init(rows: rows))])
        try store.createProfile(name: "work")
        let reopened = SettingsStore(url: url)
        #expect(reopened.active.shortcuts == ShortcutPreset.defaults)
        try reopened.selectProfile(original)
        #expect(reopened.active.shortcuts == rows)
        #expect(try ShortcutArchive(json: ShortcutArchive.export(reopened.active)).rows == rows)
        try reopened.resetPage(.shortcuts)
        #expect(reopened.active.shortcuts == ShortcutPreset.defaults)
        let change = try #require(reopened.changes.first)
        try reopened.restore(change.id, keys: [.shortcuts])
        #expect(reopened.active.shortcuts == rows)
    }

    @Test func obsoleteShortcutFilesCannotRewriteNativePreferences() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        let prior = Data(#"{"version":1,"values":{"input.keyPreset":"vim"}}"#.utf8)
        try prior.write(to: url)
        let store = SettingsStore(url: url)
        #expect(store.readError != nil)
        #expect(try Data(contentsOf: url) == prior)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("before-shortcuts").path))
        let archive = Data(#"{"version":1,"format":"folio-shortcuts","presets":{"custom":[]}}"#.utf8)
        #expect(throws: SettingsError.unsupportedVersion) { try ShortcutArchive(json: archive) }
        #expect(store.active.shortcuts == ShortcutPreset.defaults)
    }

    @Test func focusScopesCanShareKeysAndAmbiguousPrefixFailsAtomically() throws {
        let store = SettingsStore(url: nil)
        let keys = try #require(ShortcutNotation.parse("opt+cmd+j r"))
        let file = ShortcutBinding(.reverseSort, keys, scope: .file)
        let directory = ShortcutBinding(.selectAll, keys, scope: .directory)
        var tables = ShortcutOverrides(rows: [file, directory])
        try store.update([.shortcuts: .shortcuts(tables)])
        let resolver = ShortcutResolver(profile: store.active)
        #expect(resolver.bindings == [file, directory])
        let before = store.document
        let collision = ShortcutBinding(.delete, [.init("w")])
        #expect(ShortcutOverrides(fields: ["removed": [], "added": [collision.fields]]) == nil)
        #expect(!ShortcutOverrides(rows: ShortcutPreset.defaults + [collision]).isValid)
        for invalid in [ShortcutBinding(.back, [keys[0]]), .init(.open, keys),
                        .init(.fullSearch("query"), keys), .systemCenter, .init(.delete, []),
                        .init(.commandCenter, [.init(.space)]), .init(.open, [.init("q")])] {
            tables = ShortcutOverrides(rows: [file, directory, invalid])
            #expect(throws: SettingsError.invalid("values.input.shortcuts")) {
                try store.update([.shortcuts: .shortcuts(tables)])
            }
            #expect(store.document == before)
        }
    }

    @Test func incompatibleArchivesUnknownActionsAndSystemScopesAreRejected() throws {
        let store = SettingsStore(url: nil)
        let data = try ShortcutArchive.export(store.active)
        let json = String(decoding: data, as: UTF8.self)
        for (field, bad) in [
            ("commandCenter", "exec"), ("browser", "system"), ("⌘K", "⌘Space"), ("⌘K", "⌘O K"),
            ("⌘K", "A B C D E"), ("⌘K", "⌘⌘K"), ("bindings", "unknown"),
            (#""action""#, #""path":"file","action""#), ("folio-shortcuts", "other")
        ] {
            let invalid = json.replacingOccurrences(of: field, with: bad)
            #expect(invalid != json)
            #expect(throws: (any Error).self) { try ShortcutArchive(json: Data(invalid.utf8)) }
        }
        #expect(store.active.overrides.isEmpty)
    }

    @Test func eventNormalizationAndVimChordUseRealResolver() throws {
        let store = SettingsStore(url: nil)
        try store.update([.shortcuts: .shortcuts(.init(rows: [.init(.toggleHiddenItems, ShortcutNotation.parse("Z H")!)]))])
        let resolver = ShortcutResolver(profile: store.active)
        let browser = BrowserState()
        let context = CommandContext(browser: browser)
        let hidden = browser.showsHiddenItems
        for key in try #require(ShortcutNotation.parse("Z H")) {
            #expect(resolver.handle(key, in: context))
        }
        #expect(browser.showsHiddenItems != hidden)
        #if os(macOS)
        for (code, expected) in [(51, "⌫"), (120, "F2"), (96, "F5"), (123, "←"), (117, "⌦")] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
            #expect(event.shortcut == ShortcutNotation.parse(expected)?.first)
        }
        let globeH = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function,
            timestamp: 0, windowNumber: 0, context: nil, characters: "h",
            charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4))
        #expect(globeH.shortcut == nil)
        #endif
    }
}

extension ShortcutPresetTests {
    @Test func terminalDefaultsRespectExistingKeysAndPrefixes() throws {
        let old = ShortcutBinding(.reverseSort, [.init("`", modifiers: .control), .init("r", modifiers: [])])
        let new = ShortcutBinding(.window(.terminal), [.init("j")])
        let legacy = ["added": [old.fields, new.fields], "removed": []]
        let decoded = try #require(ShortcutOverrides(fields: legacy))
        #expect(decoded.rows.contains(old) && decoded.rows.contains(new))
        #expect(!decoded.rows.contains(ShortcutPreset.terminal[0]))
        #expect(decoded.rows.contains(ShortcutPreset.terminal[1]))
        #expect(ShortcutOverrides(fields: decoded.fields) == decoded)
        #expect(ShortcutCatalog.byID["window.terminal"] == .window(.terminal))

        // One slot left. Discard the colliding default before applying the cap.
        let count = 255 - (ShortcutPreset.defaults.count - ShortcutPreset.terminal.count) - 1
        let chords = try (0..<count).map { index in
            let keys = try #require(ShortcutNotation.parse("⌃⌥J \(index / 100) \((index / 10) % 10) \(index % 10)"))
            return ShortcutBinding(.reverseSort, keys).fields
        }
        let full = try #require(ShortcutOverrides(fields: ["added": [old.fields] + chords, "removed": []]))
        #expect(full.rows.count == 256 && full.rows.contains(old))
        #expect(full.rows.contains(ShortcutPreset.terminal[1]))
    }

    @Test func oldItemPinShortcutsAreDiscardedAndOtherBindingsKeepTheirKeys() throws {
        #expect(ShortcutCatalog.byID["toggleItemPin"] == nil)
        let retired = ["action": "toggleItemPin", "scope": "browser", "keys": "⌥⌘P"]
        let custom = ShortcutBinding(.reverseSort, [.init("p", modifiers: [.option, .command])])
        let fields = ["removed": [retired], "added": [retired, custom.fields]]
        let decoded = try #require(ShortcutOverrides(fields: fields))
        #expect(decoded.rows.contains(custom))
        #expect(decoded.fields["removed"]?.isEmpty == true)
        #expect(decoded.fields["added"] == [custom.fields])
        let archive = try JSONSerialization.data(withJSONObject: [
            "format": "folio-shortcuts", "version": 2, "bindings": [retired, custom.fields]
        ])
        #expect(try ShortcutArchive(json: archive).rows == [custom])
    }
}
