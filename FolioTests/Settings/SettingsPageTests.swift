import Foundation
import Testing
@testable import Folio

@MainActor
struct SettingsPageTests {
    @Test func eachPreferenceHasOneHome() {
        let keys = SettingsPage.allCases.flatMap(\.keys)
        #expect(keys.count == SettingKey.allCases.count)
        #expect(Set(keys) == Set(SettingKey.allCases))
        #expect(SettingsPage.shortcuts.keys == [.systemCommandCenter, .chordTimeout, .shortcuts])
        #expect(SettingsPage.layout.keys.contains(.fileTabStyle))
        let filter = SettingsFilter(query: "热键 关闭当前位置标签")
        #expect(filter.sections(in: SettingsProfile()).flatMap(\.keys) == [.shortcuts])
    }

    @Test func tagRuleVisibilityFollowsLayoutAndPreservesExistingProfiles() throws {
        let store = SettingsStore(url: nil)
        let key = SettingKey.statusBarTagRules
        #expect(store.active[key] == .flag(true))
        #expect(SettingsFilter(query: "状态栏 打标").sections(in: store.active).flatMap(\.keys) == [key])
        #expect(!SettingsFilter(query: "侧边栏").sections(in: store.active).flatMap(\.keys).contains(key))

        try store.applyJSON(Data(#"{"version":1,"values":{"layout.sidebarTagRules":false}}"#.utf8))
        let first = store.active.id
        try store.resetPage(.appearance)
        #expect(store.active[key] == .flag(false))
        let archive = try SettingsArchive(json: SettingsArchive.export(store.active, groups: [.layout]))
        #expect(archive.values[key] == .flag(false))
        try store.createProfile(name: "工作")
        #expect(store.active[key] == .flag(true))
        try store.selectProfile(first)
        #expect(store.active[key] == .flag(false))
        try store.resetPage(.layout)
        #expect(store.active[key] == .flag(true))
    }

    @Test func pageResetPreservesOtherPagesAndProfiles() throws {
        let store = SettingsStore(url: nil)
        try store.update([.systemCommandCenter: .flag(true)])
        let first = store.active
        try store.createProfile(name: "工作")
        try store.update([.chordTimeout: .integer(650), .shortcuts: .shortcuts(.init(rows: [])),
                          .pointerGestures: .flag(true), .fileTabStyle: .choice("floating"), .accent: .choice("teal")])
        try store.resetPage(.shortcuts)
        #expect(store.active[.pointerGestures] == .flag(true))
        #expect(store.active.shortcuts == ShortcutPreset.defaults)
        #expect(store.active[.chordTimeout] == .integer(1000))
        try store.resetPage(.appearance)
        #expect(store.active[.fileTabStyle] == .choice("floating"))
        try store.reset(.input)
        #expect(store.active.overrides == [.fileTabStyle: .choice("floating")])
        #expect(store.profiles.first == first)
    }

    @Test func navigationRemembersSearchTargets() {
        var navigation = SettingsNavigation()
        navigation.visit(.appearance, key: .sidebarRowSpacing)
        navigation.visit(.shortcuts)
        navigation.back()
        #expect(navigation.current.key == .sidebarRowSpacing)
        navigation.forward()
        #expect(navigation.current.page == .shortcuts)
        navigation.back()
        navigation.visit(.profiles)
        #expect(navigation.next.isEmpty)
    }
}
