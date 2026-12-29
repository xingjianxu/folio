import Foundation
import Testing
@testable import Folio

@MainActor
struct SidebarLocationSettingsTests {
    @Test func legacyProfilesGetDefaultsAndLayoutSearchFindsDevices() throws {
        let store = SettingsStore(url: nil)
        try store.applyJSON(Data(#"{"version":1,"values":{"layout.sidebarLocations":false}}"#.utf8))
        #expect(store.active[.sidebarLocations] == .flag(false))
        #expect(store.active.locationItems.enabled == [
            .home, .desktop, .downloads, .documents, .applications, .iCloud,
            .computer, .externalDisks, .diskImages, .network, .trash
        ])
        #expect(SettingsFilter(query: "侧边栏 外置磁盘").sections(in: store.active).flatMap(\.keys) == [.locationItems])
    }

    @Test func orderAndVisibilitySurviveProfileSwitchArchiveAndReload() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "settings.json")
        let store = SettingsStore(url: url)
        let first = store.active.id
        try store.editLocations {
            $0.visible = [.home, .network, .externalDisks, .pictures, .trash]
            $0.move(.trash, onto: .home)
            $0.move(.pictures, onto: .network)
        }
        let edited = store.active.locationItems
        #expect(edited.enabled == [.trash, .home, .externalDisks, .network, .pictures])
        try store.update([.sidebarLocations: .flag(false)])
        try store.update([.sidebarLocations: .flag(true)])
        #expect(store.active.locationItems == edited)
        let export = try SettingsArchive.export(store.active, groups: [.layout])
        let second = try store.createProfile(name: "工作")
        #expect(store.active.locationItems == .init())
        try store.editLocations { $0.visible.removeAll() }
        let reopened = SettingsStore(url: url)
        #expect(reopened.active.locationItems.enabled.isEmpty)
        try reopened.selectProfile(first)
        #expect(reopened.active.locationItems == edited)
        try reopened.resetPage(.appearance)
        #expect(reopened.active.overrides.isEmpty)
        try reopened.importSettings(SettingsArchive(json: export), groups: [.layout], into: first)
        #expect(reopened.active.locationItems == edited)
        try reopened.selectProfile(second)
        #expect(reopened.active.locationItems.enabled.isEmpty)
    }

    @Test func invalidOrdersAndUnknownPlacesDoNotOverwriteAProfile() throws {
        let store = SettingsStore(url: nil)
        try store.editLocations { $0.visible.remove(.desktop) }
        let original = store.document
        let ids = SidebarPlace.allCases.map(\.rawValue)
        let malformed: [[String: Any]] = [
            ["order": Array(ids.dropLast()), "visible": []],
            ["order": Array(ids.dropLast()) + ["home"], "visible": []],
            ["order": ids, "visible": ["desktop", "desktop"]],
            ["order": ids, "visible": ["unknown"]],
            ["order": ids, "visible": [1]],
            ["order": ids, "visible": [], "paths": ["/Volumes/Private"]]
        ]
        for invalid in malformed {
            let json = try JSONSerialization.data(withJSONObject: [
                "version": 1, "values": ["appearance.mode": "dark", "layout.locationItems": invalid]
            ])
            #expect(throws: SettingsError.invalid("values.layout.locationItems")) { try store.applyJSON(json) }
            #expect(store.document == original)
        }
    }
}
