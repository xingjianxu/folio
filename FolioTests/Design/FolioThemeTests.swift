import SwiftUI
import Testing
@testable import Folio

@MainActor
struct FolioThemeTests {
    @Test func nativeAppearanceDoesNotOverrideSystemPreferences() {
        let store = SettingsStore(url: nil)
        let theme = FolioTheme(store.active)
        #expect(theme.scheme == nil)
        #expect(theme.accent == nil)
        #expect(store.active[.fontSize] == .integer(13))
        #expect(theme.font == .system(size: 13))
        #expect(theme.metadataFont == .system(size: 12).monospacedDigit())
        #expect(theme.metadataScale * 12 == 10)
        #expect(theme.bar == .system)
        #expect(theme.fileTabStyle == .integrated)
        #expect(theme.listRows == .init(rowHeight: 20, spacing: 4, listFontSize: 13))
        #expect(theme.sidebarRows == .init(rowHeight: 26, spacing: 8))
        #expect(!theme.gridLines && theme.alternatingRows)
        #expect(!theme.marksSelection)
        let matches = SettingsFilter(query: "主题").sections(in: store.active)
        #expect(matches.map(\.group) == [.appearance])
        #expect(SettingKey(rawValue: "appearance.material") == nil)
        #expect(SettingKey(rawValue: "appearance.reduceTransparency") == nil)
        let opaque = FolioTheme(store.active, reduceTransparency: true)
        #expect(opaque.bar == .opaque)
        #expect(!opaque.marksSelection)
        let still = FolioTheme(store.active, reduceMotion: true)
        #expect(!still.marksSelection && still.reduceMotion)
        #expect(still.bar == .system)
    }

    @Test func olderSettingsDefaultToIntegratedAndPartialThemesKeepTheChosenTabStyle() throws {
        let store = SettingsStore(url: nil)
        try store.applyJSON(Data(#"{"version":1,"values":{"appearance.mode":"dark"}}"#.utf8))
        #expect(FolioTheme(store.active).fileTabStyle == .integrated)
        try store.update([.fileTabStyle: .choice("floating")])
        let legacy = Data(#"{"format":"folio-settings","version":1,"values":{"appearance.mode":"light"}}"#.utf8)
        try store.importSettings(SettingsArchive(json: legacy), groups: [.appearance], into: store.active.id)
        #expect(FolioTheme(store.active).scheme == .light)
        #expect(FolioTheme(store.active).fileTabStyle == .floating)
        try store.reset(.appearance)
        #expect(FolioTheme(store.active).fileTabStyle == .integrated)
    }

    @Test func selectionMarkFollowsColorAndContrastPreferences() {
        let profile = SettingsProfile()
        #expect(FolioTheme(profile, differentiateWithoutColor: true).marksSelection)
        #expect(FolioTheme(profile, contrast: .increased).marksSelection)
        #expect(FolioTheme(profile, differentiateWithoutColor: true, contrast: .increased).marksSelection)
        #expect(!FolioTheme(profile, reduceTransparency: true, reduceMotion: true).marksSelection)
    }

    @Test func listFontRespectsCustomSizeAndResetsToThirteenPoints() throws {
        let store = SettingsStore(url: nil)
        try store.update([.fontDesign: .choice("rounded")])
        #expect(FolioTheme(store.active).font == .system(size: 13, design: .rounded))
        try store.update([.fontSize: .integer(10)])
        #expect(FolioTheme(store.active).metadataScale == 1)
        try store.update([.fontSize: .integer(14)])
        #expect(FolioTheme(store.active).font == .system(size: 14, design: .rounded))
        #expect(FolioTheme(store.active).metadataFont == .system(size: 13, design: .rounded).monospacedDigit())
        try store.reset(.appearance)
        #expect(FolioTheme(store.active).font == .system(size: 13))
        #expect(store.active.overrides[.fontSize] == nil)
    }

    @Test func appearanceOnlyTransferIsReversibleAndDoesNotReplaceLayoutOrInput() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appending(path: "settings.json"))
        let theme: [SettingKey: SettingValue] = [
            .appearance: .choice("dark"), .accent: .choice("purple"),
            .fileTabStyle: .choice("floating"),
            .reduceMotion: .flag(true), .gridLines: .flag(true),
            .alternatingRows: .flag(false), .fontDesign: .choice("monospaced"), .fontSize: .integer(16),
            .rowHeight: .integer(40), .rowSpacing: .integer(12),
            .sidebarRowHeight: .integer(30), .sidebarRowSpacing: .integer(6)
        ]
        try store.update(theme)
        let url = directory.appending(path: "Reading.json")
        try store.exportSettings([.appearance], to: url)
        let archive = try SettingsArchive(json: Data(contentsOf: url))
        #expect(archive.values == theme)
        let id = try store.createProfile(name: "Target")
        try store.update([.sidebarWorkspace: .flag(false), .systemCommandCenter: .flag(true), .toolbarLabels: .flag(true),
                          .chordTimeout: .integer(600), .appearance: .choice("light")])
        let original = store.active
        try store.importSettings(archive, groups: [.appearance], into: id)
        let reopened = SettingsStore(url: store.url)
        let result = FolioTheme(reopened.active)
        #expect(result.scheme == .dark)
        #expect(result.accent == .purple)
        #expect(result.fileTabStyle == .floating)
        #expect(result.bar == .system)
        #expect(result.reduceMotion && !result.marksSelection)
        #expect(result.font == .system(size: 16, design: .monospaced))
        #expect(result.metadataScale * 15 == 10)
        #expect(result.listRows == .init(rowHeight: 40, spacing: 12, listFontSize: 16))
        #expect(result.sidebarRows == .init(rowHeight: 30, spacing: 6))
        #expect(!result.alternatingRows && result.gridLines)
        #expect(reopened.active.id == id)
        for key in SettingKey.allCases where key.definition.group != .appearance {
            #expect(reopened.active[key] == original[key])
        }
        let change = try #require(reopened.changes.first)
        #expect(Set(change.previous.keys) == Set(theme.keys))
        try reopened.restore(change.id, keys: [.reduceMotion])
        #expect(!FolioTheme(reopened.active).reduceMotion)
        try reopened.restore(change.id, keys: Set(theme.keys))
        #expect(reopened.active == original)
        #expect(FolioTheme(reopened.active).scheme == .light)
        #expect(FolioTheme(reopened.active).fileTabStyle == .integrated)
    }

    @Test func customDimensionsRespectMinimumClearanceAndInvalidEditsAreAtomic() throws {
        let store = SettingsStore(url: nil)
        try store.update([.rowSpacing: .integer(0)])
        #expect(FolioTheme(store.active).listRows == .init(rowHeight: 20, spacing: 0, listFontSize: 13))
        #expect(FolioTheme(store.active).listRows.iconSize == 14)
        try store.update([.rowHeight: .integer(43)])
        #expect(FolioTheme(store.active).listRows == .init(rowHeight: 43, spacing: 0, listFontSize: 13))
        #expect(FolioTheme(store.active).sidebarRows == .init(rowHeight: 26, spacing: 8))
        try store.update([.sidebarRowHeight: .integer(35), .sidebarRowSpacing: .integer(32)])
        #expect(FolioTheme(store.active).sidebarRows == .init(rowHeight: 35, spacing: 32))
        #expect(FolioTheme(store.active).listRows == .init(rowHeight: 43, spacing: 0, listFontSize: 13))
        let profile = store.active
        let bad: [SettingKey: SettingValue] = [
            .sidebarRowHeight: .integer(97), .sidebarRowSpacing: .integer(-1),
            .rowHeight: .integer(19), .rowSpacing: .integer(33), .fontSize: .integer(25),
            .fontDesign: .choice("external"), .accent: .choice("unknown")
        ]
        for (key, value) in bad {
            #expect(throws: SettingsError.invalid("values." + key.rawValue)) {
                try store.update([key: value, .reduceMotion: .flag(true)])
            }
            #expect(store.active == profile)
        }
    }
}
