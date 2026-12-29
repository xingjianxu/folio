import Foundation
import Testing
@testable import Folio

@MainActor
struct SettingsHistoryTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var url: URL { directory.appending(path: "settings.json") }
    private var history: URL { directory.appending(path: "settings.history.json") }

    @Test func appearanceCrossesProfilesWithoutIdentityCredentialsOrShortcuts() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: url)
        let source = try store.createProfile(name: "private-fixture")
        try store.update([.appearance: .choice("dark"), .shortcuts: .shortcuts(.init(rows: [])), .systemCommandCenter: .flag(true)])
        let destination = directory.appending(path: "theme.json")
        try store.exportSettings([.appearance], to: destination)
        let json = try Data(contentsOf: destination)
        let text = String(decoding: json, as: UTF8.self)
        for field in [source.uuidString, "private-fixture", "connections", "input", "password", "token", "privateKey"] {
            #expect(!text.contains(field))
        }
        let archive = try SettingsArchive(json: json)
        #expect(archive.groups == [.appearance])
        let appearance = SettingKey.allCases.filter { $0.definition.group == .appearance }
        #expect(archive.values == Dictionary(uniqueKeysWithValues: appearance.map { ($0, store.active[$0]) }))
        #expect(archive.values[.appearance] == .choice("dark"))
        #expect(archive.values[.rowHeight] == .integer(20))
        let target = try store.createProfile(name: "Target")
        try store.update([.rowHeight: .integer(31), .systemCommandCenter: .flag(true), .chordTimeout: .integer(765)])
        try store.importSettings(archive, groups: [.appearance], into: target)
        #expect(store.active.overrides == [.appearance: .choice("dark"), .systemCommandCenter: .flag(true), .chordTimeout: .integer(765)])
        #expect(SettingsStore(url: url).active == store.active)
        try store.selectProfile(source)
        #expect(store.active.shortcuts.isEmpty)
        #expect(throws: SettingsError.changedOnDisk) {
            try store.importSettings(archive, groups: [.appearance], into: target)
        }
        #expect(!String(decoding: try Data(contentsOf: history), as: UTF8.self).contains("private-fixture"))
    }

    @Test func previewAndSelectionAreNonDestructiveUntilConfirmed() throws {
        let store = SettingsStore(url: nil)
        try store.update([.systemCommandCenter: .flag(true), .appearance: .choice("dark")])
        let json = try SettingsArchive.export(store.active, groups: Set(SettingGroup.allCases))
        let target = try store.createProfile(name: "Other")
        let archive = try SettingsArchive(json: json)
        #expect(archive.groups == SettingGroup.allCases)
        #expect(store.active.overrides.isEmpty)
        #expect(throws: SettingsError.emptySelection) { try store.importSettings(archive, groups: [], into: target) }
        #expect(throws: SettingsError.emptySelection) { try SettingsArchive.export(store.active, groups: []) }
        #expect(store.changes.isEmpty)
        try store.importSettings(archive, groups: [.appearance], into: target)
        #expect(store.active.overrides == [.appearance: .choice("dark")])
        #expect(store.changes.count == 1)
    }

    @Test func preflightRejectsIncompatibleOrSensitiveInputIncludingUnselectedFields() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: url)
        try store.update([.rowHeight: .integer(31)])
        let before = try Data(contentsOf: url)
        let log = try Data(contentsOf: history)
        let document = store.document
        for text in [
            #"{"format":"folio-settings","version":999,"values":{"appearance.mode":"dark"}}"#,
            #"{"format":"folio-settings","version":true,"values":{"appearance.mode":"dark"}}"#,
            #"{"format":"folio-settings","version":1,"values":{"appearance.mode":"dark","input.chordTimeoutMilliseconds":0}}"#,
            #"{"format":"folio-settings","version":1,"values":{"appearance.mode":"dark","appearance.material":"plugin"}}"#,
            #"{"format":"folio-settings","version":1,"values":{"appearance.mode":"dark","appearance.reduceTransparency":1}}"#,
            #"{"format":"folio-settings","version":1,"values":{"appearance.mode":"dark","connections.token":"sensitive"}}"#,
            #"{"format":"folio-settings","version":1,"values":{"appearance.mode":"dark"},"password":"sensitive"}"#,
            #"{"format":"other","version":1,"values":{"appearance.mode":"dark"}}"#,
            #"{"format":"folio-settings","version":1,"values":{}}"#
        ] {
            do {
                let archive = try SettingsArchive(json: Data(text.utf8))
                try store.importSettings(archive, groups: [.appearance], into: store.active.id)
                Issue.record("Invalid file was applied")
            } catch let error as SettingsError {
                #expect(!error.localizedDescription.contains("sensitive"))
            }
        }
        #expect(store.document == document)
        #expect(try Data(contentsOf: url) == before)
        #expect(try Data(contentsOf: history) == log)
        #expect(throws: SettingsError.writeFailed) { try store.exportSettings([.appearance], to: url) }
        #expect(throws: SettingsError.writeFailed) { try store.exportSettings([.appearance], to: history) }
    }

    @Test func retiredBarSettingsPreserveOtherPreferencesAndUndoHistory() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = UUID()
        let settings = """
        {"version":2,"activeProfile":"\(profile)","profiles":[{"id":"\(profile)","name":"Test","values":{
            "appearance.material":"thick","appearance.reduceTransparency":true,"appearance.mode":"dark"
        }}]}
        """
        let change = UUID()
        let edits = """
        {"version":1,"entries":[
          {"id":"\(UUID())","profile":"\(profile)","milliseconds":2,"previous":{"appearance.material":"system"}},
          {"id":"\(change)","profile":"\(profile)","milliseconds":1,
           "previous":{"appearance.reduceTransparency":false,"appearance.mode":"light"}}
        ]}
        """
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(settings.utf8).write(to: url)
        try Data(edits.utf8).write(to: history)
        let store = SettingsStore(url: url)
        #expect(store.readError == nil && store.historyWarning == nil)
        #expect(store.active.overrides == [.appearance: .choice("dark")])
        #expect(store.changes.map(\.id) == [change])
        #expect(store.changes.first?.previous == [.appearance: .choice("light")])
        try store.restore(change, keys: [.appearance])
        #expect(store.active[.appearance] == .choice("light"))
        for file in [url, history] {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("appearance.material") && !text.contains("appearance.reduceTransparency"))
        }
    }

    @Test func oldDensityHistoryRestoresIndividualDimensions() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: url)
        try store.update([.rowHeight: .integer(31), .rowSpacing: .integer(11)])
        let change = UUID()
        let json = """
        {"version":1,"entries":[{"id":"\(change)","profile":"\(store.active.id)","milliseconds":1,
          "previous":{"appearance.density":"comfortable"}}]}
        """
        try Data(json.utf8).write(to: history)
        try store.reload()
        #expect(store.historyWarning == nil)
        try store.restore(change, keys: [.rowSpacing, .sidebarRowHeight])
        #expect(store.active[.rowSpacing] == .integer(16))
        #expect(store.active[.rowHeight] == .integer(31))
        #expect(store.active[.sidebarRowHeight] == .integer(36))
        #expect(store.active[.sidebarRowSpacing] == .integer(8))
        #expect(try !String(contentsOf: history, encoding: .utf8).contains("appearance.density"))
    }

    @Test func selectiveRestoreSurvivesReopenAndIsItselfReversible() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: url)
        let original = store.active.id
        try store.update([.appearance: .choice("light"), .rowHeight: .integer(31)])
        try store.reset(.appearance)
        try store.reset(.appearance)
        let changed = try #require(store.changes.first)
        #expect(store.changes.count == 2)
        try store.createProfile(name: "Unrelated")
        #expect(store.changes.isEmpty)
        #expect(throws: SettingsError.emptySelection) { try store.restore(changed.id, keys: [.appearance]) }
        let reopened = SettingsStore(url: url)
        try reopened.selectProfile(original)
        #expect(reopened.changes.count == 2)
        #expect(throws: SettingsError.emptySelection) { try reopened.restore(changed.id, keys: [.appearance, .shortcuts]) }
        try reopened.restore(changed.id, keys: [.appearance])
        #expect(reopened.active.overrides == [.appearance: .choice("light")])
        let undo = try #require(reopened.changes.first)
        #expect(undo.previous == [.appearance: .choice("system")])
        try reopened.restore(undo.id, keys: [.appearance])
        #expect(reopened.active.overrides.isEmpty)
        #expect(reopened.changes.count == 4)
    }

    @Test func jsonTracksInactiveProfilesAndOnlySuccessfulEditsCount() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: url)
        let first = store.active.id
        try store.update([.systemCommandCenter: .flag(true)])
        try store.createProfile(name: "Other")
        let json = String(decoding: try store.document.json(), as: UTF8.self)
        try store.applyJSON(Data(json.replacingOccurrences(of: "true", with: "false").utf8))
        #expect(store.changes.isEmpty)
        try store.selectProfile(first)
        #expect(store.changes.first?.previous == [.systemCommandCenter: .flag(true)])
        let log = try Data(contentsOf: history)
        try Data([0xff]).write(to: url)
        #expect(throws: SettingsError.invalid("$")) { try store.reset(.input) }
        #expect(store.changes.count == 2)
        #expect(try Data(contentsOf: history) == log)
    }

    @Test func unknownShortcutSettingsDoNotOverwritePreferences() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = Data(#"{"version":1,"values":{"appearance.mode":"light","input.keyPreset":false}}"#.utf8)
        try legacy.write(to: url)
        let store = SettingsStore(url: url)
        #expect(store.readError == .invalid("values.<unknown>"))
        #expect(throws: SettingsError.invalid("values.<unknown>")) { try store.update([.appearance: .choice("dark")]) }
        #expect(try Data(contentsOf: url) == legacy)
        #expect(!FileManager.default.fileExists(atPath: history.path))
    }

    @Test func damagedHistoryDoesNotBlockPreferencesOrGetOverwritten() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = SettingsStore(url: url)
        try editor.update([.appearance: .choice("dark")])
        let damaged = Data(#"{"version":99,"entries":[]}"#.utf8)
        try damaged.write(to: history)
        try editor.update([.rowHeight: .integer(31)])
        #expect(editor.historyWarning != nil)
        #expect(try Data(contentsOf: history) == damaged)
        let store = SettingsStore(url: url)
        #expect(store.historyWarning != nil)
        #expect(store.changes.isEmpty)
        try store.update([.appearance: .choice("light")])
        #expect(store.changes.count == 1)
        #expect(try Data(contentsOf: history) == damaged)
        #expect(SettingsStore(url: url).active == store.active)
    }

    @Test func historyIsBoundedPerProfile() throws {
        let store = SettingsStore(url: nil)
        let first = store.active.id
        try store.update([.systemCommandCenter: .flag(true)])
        try store.createProfile(name: "Other")
        for n in 0...SettingsHistory.limit {
            try store.update([.chordTimeout: .integer(500 + n)])
        }
        #expect(store.changes.count == SettingsHistory.limit)
        #expect(store.changes.last?.previous[.chordTimeout] == .integer(500))
        try store.selectProfile(first)
        #expect(store.changes.count == 1)
    }
}
