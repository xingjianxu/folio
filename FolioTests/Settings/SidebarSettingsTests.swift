import Foundation
import Testing
@testable import Folio

@MainActor
struct SidebarSettingsTests {
    private let panels: [SettingKey] = [
        .sidebarFavorites, .sidebarPins, .sidebarRecentFiles, .sidebarCollections, .sidebarLocations, .sidebarTree
    ]

    @Test func panelChoicesAreIndependentAndPersistPerProfile() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "settings.json")
        let store = SettingsStore(url: url)
        let first = store.active.id
        let matches = SettingsFilter(query: "侧边栏").sections(in: store.active).flatMap(\.keys)
        for panel in panels {
            #expect(matches.contains(panel))
            #expect(store.active[panel] == .flag(true))
            try store.update([panel: .flag(false)])
            #expect(store.active.overrides == [panel: .flag(false)])
            try store.resetPage(.appearance)
            #expect(store.active.overrides.isEmpty)
        }
        let hidden = Dictionary(uniqueKeysWithValues: panels.map { ($0, SettingValue.flag(false)) })
        try store.update(hidden)
        let second = try store.createProfile(name: "工作")
        #expect(panels.allSatisfy { store.active[$0] == .flag(true) })
        try store.update([.sidebarTree: .flag(false)])
        let reopened = SettingsStore(url: url)
        #expect(reopened.active.id == second)
        #expect(reopened.active.overrides == [.sidebarTree: .flag(false)])
        try reopened.selectProfile(first)
        #expect(reopened.active.overrides == hidden)
        let archive = try SettingsArchive(json: SettingsArchive.export(reopened.active, groups: [.layout]))
        var expected = hidden
        expected[.locationItems] = .locationItems(.init())
        expected[.statusBarTagRules] = .flag(true)
        #expect(archive.values == expected)
        try reopened.resetPage(.appearance)
        #expect(panels.allSatisfy { reopened.active[$0] == .flag(true) })
        try reopened.selectProfile(second)
        #expect(reopened.active.overrides == [.sidebarTree: .flag(false)])
    }

    @Test func legacyProfilesLoadAndMalformedPanelValuesAreRejectedAtomically() throws {
        let store = SettingsStore(url: nil)
        try store.applyJSON(Data(#"{"version":1,"values":{"appearance.mode":"dark"}}"#.utf8))
        #expect(panels.allSatisfy { store.active[$0] == .flag(true) })
        try store.applyJSON(Data(#"{"version":1,"values":{"layout.showSingleSpace":false}}"#.utf8))
        #expect(store.active.overrides.isEmpty)
        let mixed = #"{"version":1,"values":{"layout.showSingleSpace":false,"layout.sidebarWorkspace":true,"layout.sidebarTree":false}}"#
        try store.applyJSON(Data(mixed.utf8))
        #expect(store.active.overrides == [.sidebarTree: .flag(false)])
        let original = store.document
        for key in (panels + [.statusBarTagRules]).map(\.rawValue) + ["layout.showSingleSpace", "layout.sidebarWorkspace"] {
            let invalid = """
            {"version":1,"values":{"appearance.mode":"dark","\(key)":1}}
            """
            #expect(throws: SettingsError.invalid("values." + key)) {
                try store.applyJSON(Data(invalid.utf8))
            }
            #expect(store.document == original)
        }
    }
}
