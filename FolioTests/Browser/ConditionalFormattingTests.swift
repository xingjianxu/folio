import Foundation
import Testing
@testable import Folio

@MainActor
struct ConditionalFormattingTests {
    private func facts(_ path: String = "/work/raw/Art.PDF") -> BrowserRowFormatting.Facts {
        var resource = FolioResource()
        resource.address.local.kind = .file
        resource.address.local.path = Data(path.utf8)
        resource.capabilities.read = true
        let now = Date(timeIntervalSince1970: 2_000_000)
        let file = BrowserItem(id: "fixture", name: "Art.PDF", kind: .file, byteCount: 42,
                               modifiedAt: now.addingTimeInterval(-86_400), resource: resource)
        return .init(item: file, tags: ["待发布"], now: now)
    }

    @Test func profileScopesCombineOnlyMatchingFieldsByStablePriority() throws {
        let space = UUID()
        let store = SettingsStore(url: nil)
        let rules: [FormattingRule] = [
            .init(priority: 4, scope: .directory, target: "/work",
                  conditions: [.init(kind: .suffix, value: "pdf"), .init(kind: .minimumBytes, value: "42"),
                               .init(kind: .tag, value: "待发布")], style: RowStyle(name: .green, size: .pink)),
            .init(priority: 3, scope: .space, target: space.uuidString, style: RowStyle(name: .blue, badge: .heart)),
            .init(priority: 4, style: RowStyle(size: .brown)),
            .init(priority: 2, style: .emphasis),
            .init(enabled: false, priority: 5, style: .muted)
        ]
        try store.update([.formatting: .formatting(rules)])
        #expect(BrowserRowFormatting(profile: store.active, space: space).resolve(facts()) == RowStyle())
        try store.update([.formattingEnabled: .flag(true)])
        let saved = try SettingsDocument(json: store.document.json()).active
        #expect(saved == store.active)
        let format = BrowserRowFormatting(profile: saved, space: space)
        let style = format.resolve(facts())
        #expect(style == RowStyle(name: .green, size: .brown, background: .purple, face: .bold, badge: .heart))
        #expect(format.resolve(facts("/worker/Art.PDF")).name == .blue)
        var noTag = facts()
        noTag.tags = []
        #expect(format.resolve(noTag).name == .blue)
        #expect(BrowserRowFormatting(profile: saved, space: UUID()).resolve(noTag).badge == .star)
        try store.update([.formattingEnabled: .flag(false)])
        #expect(BrowserRowFormatting(profile: store.active, space: space).resolve(facts()) == RowStyle())
        #expect(store.active[.formatting] == .formatting(rules))
        let archive = try SettingsArchive(json: SettingsArchive.export(store.active, groups: [.rules]))
        #expect(archive.values[.formatting] == .formatting(rules))
    }

    @Test func measurementsLinksCapabilitiesAndTimeUseKnownValuesOnly() {
        let file = facts()
        #expect(file.matches(.init(kind: .readOnly)))
        #expect(file.matches(.init(kind: .recentDays, value: "1")))
        #expect(!file.matches(.init(kind: .olderDays, value: "1")))
        #expect(file.matches(.init(kind: .maximumBytes, value: "42")))
        #expect(!file.matches(.init(kind: .maximumBytes, value: "41")))
        var link = FolioResource()
        link.address.local.kind = .symlink
        let symlink = BrowserItem(id: "link", name: "Alias", kind: .file, resource: link)
        #expect(BrowserRowFormatting.Facts(item: symlink).matches(.init(kind: .symlink)))
        let folder = BrowserItem(id: "folder", name: "Empty.pdf", kind: .directory)
        var snapshot = BrowserRowFormatting.Facts(item: folder)
        for kind: FormattingRule.Condition.Kind in [.readOnly, .empty, .gitDirty, .gitClean, .symlink] {
            #expect(!snapshot.matches(.init(kind: kind)))
        }
        #expect(!snapshot.matches(.init(kind: .maximumBytes, value: "0")))
        #expect(!snapshot.matches(.init(kind: .suffix, value: "pdf")))
        snapshot.directorySize = .measured(.init())
        snapshot.git = .dirty
        #expect(snapshot.matches(.init(kind: .empty)))
        #expect(snapshot.matches(.init(kind: .gitDirty)))
        #expect(!snapshot.matches(.init(kind: .gitClean)))
        var size = FolioDirectorySize()
        size.fileCount = 1
        snapshot.directorySize = .measured(size)
        #expect(!snapshot.matches(.init(kind: .empty)))
    }

    @Test func selectionFocusErrorsAndIncreasedContrastKeepNativePresentation() throws {
        var profile = SettingsProfile()
        let conditions: [FormattingRule.Condition] = [.init(kind: .directory)]
        try profile.set(.formatting([.init(conditions: conditions, style: .project),
                                     .init(conditions: conditions, style: .muted)]), for: .formatting)
        try profile.set(.flag(true), for: .formattingEnabled)
        let format = BrowserRowFormatting(profile: profile, space: nil)
        var folder = BrowserRowFormatting.Facts(item: .init(id: "id", name: "Project", kind: .directory))
        #expect(format.resolve(folder).icon(for: folder.item) == "folder.fill")
        #expect(format.resolve(folder).opacity == .reduced)
        #expect(format.resolve(folder, selected: true) == RowStyle())
        #expect(format.resolve(folder, focused: true) == RowStyle())
        #expect(format.resolve(folder, warning: true) == RowStyle())
        #expect(BrowserRowFormatting(profile: profile, space: nil, highContrast: true).resolve(folder) == RowStyle())
        folder.directorySize = .unreadable("无法读取")
        #expect(format.resolve(folder) == RowStyle())
    }

    @Test func gitSubscriptionsStayWithinEnabledDirectoryScope() throws {
        var profile = SettingsProfile()
        let rule = FormattingRule(scope: .directory, target: "/work", conditions: [.init(kind: .gitDirty)])
        try profile.set(.formatting([rule]), for: .formatting)
        var resource = FolioResource()
        resource.address.local.kind = .directory
        resource.address.local.path = Data("/work/Project".utf8)
        var folder = BrowserItem(id: "id", name: "Project", kind: .directory, resource: resource)
        #expect(BrowserRowFormatting(profile: profile, space: nil).gitFolder(for: folder) == nil)
        try profile.set(.flag(true), for: .formattingEnabled)
        let format = BrowserRowFormatting(profile: profile, space: nil)
        #expect(format.gitFolder(for: folder) != nil)
        folder.resource?.address.local.path = Data("/worker/Project".utf8)
        #expect(format.gitFolder(for: folder) == nil)
    }

    @Test func invalidRulesAndUnknownJSONFieldsCannotReplaceSavedStyles() throws {
        let store = SettingsStore(url: nil)
        try store.update([.formatting: .formatting([.init()])])
        let before = store.document
        for rule: FormattingRule in [
            .init(priority: 1000), .init(scope: .directory, target: "/foo/../bar"),
            .init(scope: .space, target: "missing"), .init(conditions: []),
            .init(conditions: [.init(kind: .suffix, value: ".bad")]),
            .init(conditions: [.init(kind: .recentDays, value: "-1")]), .init(style: RowStyle())
        ] {
            #expect(throws: SettingsError.self) { try store.update([.formatting: .formatting([rule])]) }
        }
        let json = String(decoding: try before.json(), as: UTF8.self)
        let invalid = json.replacingOccurrences(of: "\"priority\"", with: "\"script\":1,\"priority\"")
        #expect(throws: SettingsError.self) { try store.applyJSON(Data(invalid.utf8)) }
        #expect(store.document == before)
        #expect(store.changes.count == 1)
    }
}
