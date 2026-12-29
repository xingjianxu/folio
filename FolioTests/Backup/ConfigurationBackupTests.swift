import Foundation
import Testing
@testable import Folio

@MainActor
struct ConfigurationBackupTests {
    @Test func restoresOnlySelectedPreferencesAndLeavesCredentialsOutOfExports() throws {
        try withStore { store, defaults in
            defaults.set("fixture-secret", forKey: "FolioConnectionPassword")
            defaults.set(Data("fixture-private-key".utf8), forKey: "FolioSSHPrivateKey")
            var original = CopyPreset()
            original.name = "原有名称"
            store.copy.save(original)
            var source = FolioSourceKey()
            source.instanceID = "fixture"
            source.sourceID = "root"
            store.views[source] = .manual

            let all = try store.export(Set(store.available))
            let json = String(decoding: all, as: UTF8.self)
            #expect(!json.contains("fixture-secret"))
            #expect(!json.contains("PrivateKey"))
            #expect(try ConfigurationBackup.decode(all).categories == ConfigurationBackupCategory.allCases)

            var imported = CopyPreset()
            imported.name = "导入名称"
            let archive = ConfigurationBackup(windows: true, spaces: nil, layouts: nil, views: [:],
                                       copyPresets: [imported], templates: nil)
            try store.validate(archive, categories: [.copyPresets])
            // Dismissing after visiting preview leaves every store unchanged.
            #expect(store.copy.presets == [original])
            #expect(store.views[source] == .manual)
            #expect(!store.windowPolicy.allowsMultiple)
            let outcomes = try store.restore(archive, categories: [.copyPresets])
            #expect(outcomes.count == 1)
            #expect(outcomes.first?.error == nil)
            #expect(store.copy.presets == [imported])
            #expect(CopyPresetStore(defaults: defaults).presets == [imported])
            #expect(store.views[source] == .manual)
            #expect(!store.windowPolicy.allowsMultiple)
            #expect(defaults.string(forKey: "FolioConnectionPassword") == "fixture-secret")

            let single = try store.export([.views])
            #expect(try ConfigurationBackup.decode(single).categories == [.views])
        }
    }

    @Test func malformedSelectedCategoryPreventsAllWritesAndUnknownKeysStayOutOfConfiguration() throws {
        try withStore { store, defaults in
            let broken = Data("""
                {"format":"folio-native-configuration","version":1,
                 "windows":true,"views":{"unknown source":999},"password":"external secret"}
                """.utf8)
            let archive = try ConfigurationBackup.decode(broken)
            #expect(throws: ConfigurationBackup.Failure.self) {
                try store.restore(archive, categories: [.windows, .views])
            }
            #expect(!store.windowPolicy.allowsMultiple)
            #expect(defaults.object(forKey: "password") == nil)
            _ = try store.restore(archive, categories: [.windows])
            #expect(store.windowPolicy.allowsMultiple)
            #expect(!String(decoding: try store.export([.windows]), as: UTF8.self).contains("password"))
            #expect(throws: ConfigurationBackup.Failure.self) {
                try ConfigurationBackup.decode(Data("{\"format\":\"folio-native-configuration\",\"version\":2}".utf8))
            }
        }
    }

    @Test func restoresPortableSpacePreferencesWithoutReplacingWindowOrOtherSpaces() throws {
        try withStore { store, _ in
            let windows = try #require(store.windows)
            let defaultSpace = try #require(windows.spaces.first)
            let other = SpaceConfiguration(name: "其他空间")
            try windows.addSpace(other)
            let session = windows.open(UUID(), multiple: false) { _ in }
            let activeWorkspace = session.workspace
            var incoming = SpaceConfiguration()
            incoming.shortcut = "⌘1"
            incoming.defaultSelection = .checkbox
            incoming.isPinned = true
            incoming.group = TabGroup(name: "Studio")
            let archive = ConfigurationBackup(
                windows: nil, spaces: .init(configurations: [incoming], showsSingleSpace: true),
                layouts: nil, views: nil, copyPresets: nil, templates: nil
            )
            let outcomes = try store.restore(archive, categories: [.spaces])
            #expect(outcomes.first?.error == nil)
            #expect(windows.spaces.map(\.id) == [defaultSpace.id, other.id])
            #expect(windows.spaces.first?.shortcut == "⌃⌘1")
            #expect(windows.showsSingleSpace)
            #expect(session.workspace === activeWorkspace)
            #expect(session.space.defaultSelection == .checkbox)
            #expect(session.space.isPinned && session.space.group == incoming.group)
        }
    }

    private func withStore(_ run: (ConfigurationBackupStore, UserDefaults) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "FolioBackupTest-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try ConfigurationBackupStore(
            windowPolicy: MainWindowPolicy(defaults: defaults),
            windows: WindowSessionStore(url: root.appending(path: "windows.json")),
            layouts: LayoutPresetStore(url: root.appending(path: "layouts.json")),
            views: DirectorySizePolicies(defaults: defaults),
            copy: CopyPresetStore(defaults: defaults),
            templates: StaticTemplateStore(defaults: defaults)
        )
        try run(store, defaults)
    }
}
