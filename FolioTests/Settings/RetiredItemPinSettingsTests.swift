import Foundation
import Testing
@testable import Folio

@MainActor
struct RetiredItemPinSettingsTests {
    @Test func upgradeRewritesAllProfilesAndHistoryAndRetainsOtherSettings() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let url = root.appending(path: "settings.json")
        let historyURL = root.appending(path: "settings.history.json")
        let one = UUID(), two = UUID(), historyID = UUID()
        let legacyShortcut = ["action": "toggleItemPin", "scope": "browser", "keys": "⌥⌘P"]
        let keptShortcut = ShortcutBinding(.reverseSort, [.init("p", modifiers: [.option, .command])])
        let shortcuts = ["removed": [legacyShortcut], "added": [legacyShortcut, keptShortcut.fields]]
        let settings = [
            ["id": one.uuidString, "name": "One", "values": ["layout.sidebarPins": false, "layout.sidebarFavorites": false]],
            ["id": two.uuidString, "name": "Two", "values": ["layout.sidebarPins": true, "input.shortcuts": shortcuts]]
        ] as [[String: Any]]
        let json = try JSONSerialization.data(withJSONObject: ["version": 2, "activeProfile": two.uuidString, "profiles": settings])
        let history = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "entries": [
                ["id": UUID().uuidString, "profile": two.uuidString, "milliseconds": 3,
                 "previous": ["layout.sidebarPins": true]],
                ["id": historyID.uuidString, "profile": two.uuidString, "milliseconds": 2,
                 "previous": ["layout.sidebarPins": false, "layout.sidebarTree": false, "input.shortcuts": shortcuts]]
            ]
        ])
        try json.write(to: url)
        try history.write(to: historyURL)

        let store = SettingsStore(url: url)
        #expect(store.readError == nil && store.historyWarning == nil && store.itemPinCleanupWarning == nil)
        #expect(store.profiles.map(\.id) == [one, two])
        #expect(store.active.id == two && store.active.shortcuts.contains(keptShortcut))
        #expect(store.profiles[0][.sidebarFavorites] == .flag(false))
        #expect(store.changes.map(\.id) == [historyID])
        #expect(store.changes[0].previous[.sidebarTree] == .flag(false))
        let cleanSettings = try Data(contentsOf: url)
        let cleanHistory = try Data(contentsOf: historyURL)
        for bytes in [cleanSettings, cleanHistory] {
            let content = String(decoding: bytes, as: UTF8.self)
            #expect(!content.contains("layout.sidebarPins") && !content.contains("toggleItemPin"))
        }
        try store.reload()
        #expect(try Data(contentsOf: url) == cleanSettings)
        #expect(try Data(contentsOf: historyURL) == cleanHistory)
        try store.restore(historyID, keys: [.sidebarTree, .shortcuts])
        #expect(store.active[.sidebarTree] == .flag(false) && store.active.shortcuts.contains(keptShortcut))
    }

    @Test func malformedLegacyProfilesAndHistoryAreReportedAndPreserved() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let url = root.appending(path: "settings.json")
        let historyURL = root.appending(path: "settings.history.json")
        let invalidSettings = Data(#"{"version":1,"values":{"layout.sidebarPins":false,"layout.sidebarTree":1}}"#.utf8)
        try invalidSettings.write(to: url)
        let store = SettingsStore(url: url)
        #expect(store.readError != nil && store.itemPinCleanupWarning != nil)
        #expect(try Data(contentsOf: url) == invalidSettings)

        try Data(#"{"version":1,"values":{"layout.sidebarPins":true}}"#.utf8).write(to: url)
        let invalidHistory = Data("""
        {"version":1,"entries":[{"id":"\(UUID())","profile":"\(UUID())","milliseconds":1,
        "previous":{"layout.sidebarPins":true,"layout.sidebarTree":1}}]}
        """.utf8)
        try invalidHistory.write(to: historyURL)
        try store.reload()
        #expect(store.readError == nil && store.historyWarning != nil && store.itemPinCleanupWarning != nil)
        #expect(try Data(contentsOf: historyURL) == invalidHistory)
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("layout.sidebarPins"))
    }
}
