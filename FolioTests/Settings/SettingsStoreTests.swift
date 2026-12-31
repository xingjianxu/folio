import Foundation
import Security
import Testing
@testable import Folio

@MainActor
struct SettingsStoreTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var url: URL { directory.appending(path: "settings.json") }

    private func install(_ bytes: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
    }

    @Test func editorCannotOverwriteAnUpdatedOrSwitchedProfile() throws {
        let store = SettingsStore(url: nil)
        let original = store.active
        try store.update([.formattingEnabled: .flag(true)], editing: original)
        let updated = store.active
        #expect(updated != original)
        #expect(throws: SettingsError.changedProfile) {
            try store.update([.formattingEnabled: .flag(false)], editing: original)
        }
        #expect(store.active == updated)
        let id = try store.createProfile(name: "临时")
        try store.selectProfile(id)
        #expect(throws: SettingsError.changedProfile) {
            try store.update([.formattingEnabled: .flag(true)], editing: updated)
        }
        #expect(store.active.id == id && store.active.overrides.isEmpty)
    }

    @Test func allGroupsHaveValidNativeDefaults() throws {
        let store = SettingsStore(url: url)
        #expect(store.readError == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(Set(SettingKey.allCases.map { $0.definition.group }) == Set(SettingGroup.allCases))
        for key in SettingKey.allCases {
            #expect(key.definition.accepts(store.active[key]))
            #expect(store.active[key] == key.definition.defaultValue)
        }
        #expect(store.active[.appearance] == .choice("system"))
        #expect(store.active[.rowHeight] == .integer(20))
        #expect(store.active[.showHidden] == .flag(false))
        #expect(store.active.shortcuts == ShortcutPreset.defaults)
    }

    @Test func legacyRowSettingsMigrateOnReadAndExportOnlyNumbers() throws {
        for (mode, height, gap, sidebarHeight, sidebarGap) in [
            ("automatic", 20, 4, 28, 8), ("compact", 20, 4, 20, 4),
            ("standard", 28, 8, 28, 8), ("comfortable", 36, 16, 36, 16),
            ("custom", 45, 0, 45, 0)
        ] {
            let json = """
            {"version":1,"values":{"appearance.density":"\(mode)","appearance.rowHeight":45,"appearance.rowSpacing":0}}
            """
            let document = try SettingsDocument(json: Data(json.utf8))
            let profile = document.active
            #expect(profile[.rowHeight] == .integer(height))
            #expect(profile[.rowSpacing] == .integer(gap))
            #expect(profile[.sidebarRowHeight] == .integer(sidebarHeight))
            #expect(profile[.sidebarRowSpacing] == .integer(sidebarGap))
            let saved = try document.json()
            #expect(!String(decoding: saved, as: UTF8.self).contains("appearance.density"))
            #expect(try SettingsDocument(json: saved) == document)
            let archive = try SettingsArchive.export(profile, groups: [.appearance])
            #expect(!String(decoding: archive, as: UTF8.self).contains("appearance.density"))
        }
        let old = Data(#"{"format":"folio-settings","version":1,"values":{"appearance.density":"custom"}}"#.utf8)
        let archive = try SettingsArchive(json: old)
        #expect(archive.values[.rowHeight] == .integer(28))
        #expect(archive.values[.rowSpacing] == .integer(8))
        let invalid = Data(#"{"version":1,"values":{"appearance.density":"other"}}"#.utf8)
        #expect(throws: SettingsError.invalid("values.appearance.density")) { try SettingsDocument(json: invalid) }
    }

    @Test func profilesSwitchAndRestoreWithoutSharingOverrides() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: url)
        let first = store.active.id
        try store.update([.appearance: .choice("dark"), .showHidden: .flag(true)])
        let second = try store.createProfile(name: "  写作  ")
        #expect(store.active.name == "写作")
        #expect(store.active.overrides.isEmpty)
        try store.update([.systemCommandCenter: .flag(true), .chordTimeout: .integer(800)])
        let reopened = SettingsStore(url: url)
        #expect(reopened.active.id == second)
        #expect(reopened.active[.chordTimeout] == .integer(800))
        #expect(reopened.active[.showHidden] == .flag(false))
        try reopened.selectProfile(first)
        #expect(reopened.active[.appearance] == .choice("dark"))
        #expect(reopened.active[.showHidden] == .flag(true))
        #expect(reopened.active.shortcuts == ShortcutPreset.defaults)
        try reopened.update([.showHidden: SettingKey.showHidden.definition.defaultValue])
        #expect(reopened.active.overrides == [.appearance: .choice("dark")])
        #expect(SettingsStore(url: url).active == reopened.active)
        try reopened.selectProfile(second)
        #expect(reopened.active == store.active)
    }

    @Test func singleProfileMigrationIsDeferredUntilWriteAndJSONCanBeEdited() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = Data(#"{"version":1,"values":{"appearance.mode":"dark","views.showHidden":true}}"#.utf8)
        try install(old)
        let store = SettingsStore(url: url)
        #expect(store.active[.appearance] == .choice("dark"))
        #expect(try Data(contentsOf: url) == old)
        let changed = String(decoding: try store.document.json(), as: UTF8.self)
            .replacingOccurrences(of: "dark", with: "light")
        try store.applyJSON(Data(changed.utf8))
        let result = try Data(contentsOf: url)
        let root = try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
        #expect(root["version"] as? Int == 2)
        #expect(store.active[.appearance] == .choice("light"))
        #expect(store.active[.showHidden] == .flag(true))
        #expect(SettingsStore(url: url).document == store.document)
    }

    @Test func rejectedEditsAreAtomicInMemoryAndOnDisk() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: url)
        try store.createProfile(name: "Video")
        let before = try Data(contentsOf: url)
        let previous = store.document
        #expect(throws: SettingsError.invalid("profiles[2].name")) { try store.createProfile(name: "  video") }
        #expect(throws: SettingsError.invalid("profiles[2].name")) { try store.createProfile(name: "  ") }
        #expect(throws: SettingsError.invalid("activeProfile")) { try store.selectProfile(UUID()) }
        #expect(throws: SettingsError.invalid("values.input.chordTimeoutMilliseconds")) {
            try store.update([.systemCommandCenter: .flag(true), .chordTimeout: .integer(5001)])
        }
        #expect(throws: SettingsError.invalid("values.views.showHidden")) {
            try store.update([.showHidden: .integer(1)])
        }
        #expect(throws: SettingsError.unsupportedVersion) {
            try store.applyJSON(Data(#"{"version":99,"values":{}}"#.utf8))
        }
        #expect(store.document == previous)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func invalidInactiveProfileReportsFieldAndPreservesBytesUntilRepaired() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let raw = """
        {"version":2,"activeProfile":"\(id)","profiles":[
            {"id":"\(id)","name":"A","values":{"input.chordTimeoutMilliseconds":750}},
            {"id":"\(UUID())","name":"B","values":{"appearance.mode":"sensitive-fixture"}}
        ]}
        """
        let damaged = Data(raw.utf8)
        try install(damaged)
        let store = SettingsStore(url: url)
        let problem = SettingsError.invalid("profiles[1].values.appearance.mode")
        #expect(store.readError == problem)
        #expect(!problem.localizedDescription.contains("sensitive-fixture"))
        #expect(store.active.overrides.isEmpty)
        #expect(throws: problem) { try store.update([.toolbarLabels: .flag(true)]) }
        #expect(try Data(contentsOf: url) == damaged)
        try install(Data(raw.replacingOccurrences(of: "sensitive-fixture", with: "dark").utf8))
        try store.reload()
        #expect(store.readError == nil)
        #expect(store.active.shortcuts == ShortcutPreset.defaults && store.active[.chordTimeout] == .integer(750))
        try store.update([.toolbarLabels: .flag(true)])
    }

    @Test func malformedOrSensitiveJSONNeverEntersSnapshotsOrErrors() throws {
        let store = SettingsStore(url: nil)
        for text in [
            #"{"version":1,"password":"sensitive-fixture","values":{}}"#,
            #"{"version":1,"values":{"connections.token":"sensitive-fixture"}}"#,
            #"{"version":1,"values":{"sensitive-fixture":"ignored"}}"#,
            #"{"version":1,"values":{"views.showHidden":1}}"#,
            #"{"version":1,"values":{"input.chordTimeoutMilliseconds":100.5}}"#,
            #"{"version":true,"values":{}}"#,
            #"{"version":1,"values":{"input.keyPreset":{"privateKey":"sensitive-fixture"}}}"#,
            #"{"version":1,"values":{"appearance.mode":"sensitive-fixture""#
        ] {
            do {
                try store.applyJSON(Data(text.utf8))
                Issue.record("An invalid settings file was accepted")
            } catch let error as SettingsError {
                #expect(!error.localizedDescription.contains("sensitive-fixture"))
                #expect(!String(reflecting: error).contains("sensitive-fixture"))
            }
        }
        #expect(!String(decoding: try store.document.json(), as: UTF8.self).contains("sensitive-fixture"))
        #expect(store.active.overrides.isEmpty)
    }

    @Test func staleAndDamagedExternalEditsCannotBeOverwritten() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = SettingsStore(url: url)
        try editor.update([.appearance: .choice("dark")])
        let other = SettingsStore(url: url)
        try other.update([.appearance: .choice("light")])
        #expect(throws: SettingsError.changedOnDisk) { try editor.selectProfile(editor.active.id) }
        #expect(editor.active[.appearance] == .choice("dark"))
        try editor.reload()
        #expect(editor.active == other.active)
        let damaged = Data([0xFF, 0xFF])
        try install(damaged)
        #expect(throws: SettingsError.invalid("$")) { try editor.createProfile(name: "Repair") }
        #expect(throws: SettingsError.invalid("$")) { try editor.reload() }
        #expect(editor.active == other.active)
        #expect(try Data(contentsOf: url) == damaged)
    }

    @Test func keychainQueriesAreScopedAndSeparateFromJSON() throws {
        let store = SettingsStore(url: nil)
        let connection = UUID()
        let first = ProfileCredentials.Account(profile: store.active.id, connection: connection)
        let second = ProfileCredentials.Account(profile: try store.createProfile(name: "其他"), connection: connection)
        let third = ProfileCredentials.Account(profile: store.active.id, connection: UUID())
        let accounts = try [first, second, third].map {
            try #require($0.query[kSecAttrAccount as String] as? String)
        }
        #expect(Set(accounts).count == 3)
        let json = String(decoding: try store.document.json(), as: UTF8.self)
        #expect(!json.contains(connection.uuidString))
        #expect(!json.contains("cn.bixlab.Folio.Native.connections"))
    }

    @Test func failedAtomicReplacementKeepsThePublishedProfileAndFile() throws {
        let manager = FileManager.default
        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? manager.removeItem(at: directory)
        }
        let store = SettingsStore(url: url)
        try store.update([.rowHeight: .integer(31)])
        let original = try Data(contentsOf: url)
        let previous = store.document
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        #expect(throws: SettingsError.writeFailed) { try store.createProfile(name: "Unavailable") }
        #expect(store.document == previous)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func duplicateIDsAndDanglingSelectionRejectTheWholeDocument() throws {
        let store = SettingsStore(url: nil)
        let id = store.active.id
        let previous = store.document
        let duplicate = """
        {"version":2,"activeProfile":"\(id)","profiles":[
          {"id":"\(id)","name":"A","values":{}},
          {"id":"\(id)","name":"B","values":{}}
        ]}
        """
        let missing = """
        {"version":2,"activeProfile":"\(UUID())","profiles":[{"id":"\(id)","name":"A","values":{}}]}
        """
        #expect(throws: SettingsError.invalid("profiles[1].id")) { try store.applyJSON(Data(duplicate.utf8)) }
        #expect(throws: SettingsError.invalid("activeProfile")) { try store.applyJSON(Data(missing.utf8)) }
        #expect(store.document == previous)
    }
}
