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
