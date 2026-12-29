import Foundation
import Testing
@testable import Folio

@MainActor
struct SettingsFilterTests {
    @Test func searchIncludesOptionsAndKeysAndCombinesWithScope() throws {
        let store = SettingsStore(url: nil)
        var filter = SettingsFilter()
        let sections = filter.sections(in: store.active)
        #expect(sections.map(\.group) == SettingGroup.allCases)
        #expect(Set(sections.flatMap(\.keys)) == Set(SettingKey.allCases))
        filter.query = "  输入  关闭当前位置标签 "
        #expect(filter.sections(in: store.active).flatMap(\.keys) == [.shortcuts])
        try store.update([.chordTimeout: .integer(750)])
        filter.query = "750"
        #expect(filter.sections(in: store.active).flatMap(\.keys) == [.chordTimeout])
        filter.group = .appearance
        #expect(filter.sections(in: store.active).isEmpty)
        filter.query = "列表密度"
        #expect(filter.sections(in: store.active).isEmpty)
        filter.query = "appearance.rowHeight 列表行高"
        #expect(filter.sections(in: store.active).flatMap(\.keys) == [.rowHeight])
        filter.query = ""
        filter.modifiedOnly = true
        #expect(filter.sections(in: store.active).isEmpty)
        try store.update([.rowHeight: .integer(31), .restoreWindows: .flag(false)])
        #expect(filter.sections(in: store.active).flatMap(\.keys) == [.rowHeight])
        try store.createProfile(name: "空白")
        #expect(filter.sections(in: store.active).isEmpty)
    }

    @Test func resetUsesActiveProfileAndWholeGroupEvenWhenFiltered() throws {
        let store = SettingsStore(url: nil)
        try store.update([.appearance: .choice("dark")])
        let first = store.active
        try store.createProfile(name: "阅读")
        try store.update([.appearance: .choice("light"), .rowHeight: .integer(31), .systemCommandCenter: .flag(true)])
        let visible = SettingsFilter(query: "列表行高").sections(in: store.active)
        #expect(visible.flatMap(\.keys) == [.rowHeight])
        let group = try #require(visible.first?.group)
        try store.reset(group)
        #expect(store.active.overrides == [.systemCommandCenter: .flag(true)])
        let reloaded = try SettingsDocument(json: store.document.json())
        #expect(reloaded.profiles.first == first)
        #expect(reloaded.active == store.active)
    }
}
