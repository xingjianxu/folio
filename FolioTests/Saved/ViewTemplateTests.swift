import Foundation
import Testing
@testable import Folio

@MainActor
struct ViewTemplateTests {
    private let parent = SampleDirectorySource.album
    private let child = SampleDirectorySource.cover

    private func folder(_ path: [UInt8], instance: String = "fixture") -> BrowserLocation {
        var location = FolioLocation()
        location.source.instanceID = instance
        location.source.sourceID = "local"
        location.address.local.kind = .directory
        location.address.local.path = Data(path)
        return BrowserLocation(location)
    }

    @Test func sortingOnlyInheritsOtherFieldsAcrossMissingAncestorsAndReload() throws {
        let suite = "ViewTemplateTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ViewTemplateStore(defaults: defaults)
        let base = folder([47, 255])
        let nested = folder([47, 255, 47, 97, 47, 98])
        let fields = FileViewOverrides(kind: .gallery, columns: [.kind, .size],
                                       sort: SortSpec(keys: [.asc(.kind)]),
                                       filter: FileViewFilter(text: "Photo", showsHidden: true),
                                       group: GroupSpec(levels: [.asc(.kind)]))
        var template = FileViewTemplate(name: "图片", fields: fields)
        try store.save(template)
        try store.saveRule(DirectoryViewRule(templateID: template.id), for: base)
        let sort = SortSpec(keys: [.desc(.modified), .asc(.name())])
        try store.saveRule(DirectoryViewRule(overrides: FileViewOverrides(sort: sort)), for: nested)
        let restored = ViewTemplateStore(defaults: defaults)
        let expected = FileViewConfiguration(kind: .gallery, columns: [.kind, .size], sort: sort,
                                             filter: FileViewFilter(text: "Photo", showsHidden: true),
                                             group: try #require(fields.group))
        #expect(restored.resolvedView(for: nested) == expected)
        #expect(restored.resolvedView(for: base).sort == fields.sort)
        #expect(restored.resolvedView(for: folder([47, 255, 47, 97, 47, 98], instance: "other")) == FileViewConfiguration())
        template.fields.kind = .grid
        try restored.save(template)
        #expect(restored.resolvedView(for: nested).kind == .grid)
        #expect(restored.resolvedView(for: nested).sort == sort)
    }

    @Test func eachFieldUsesItsHighestPriorityAndDeletedTemplatesFallThrough() throws {
        let store = ViewTemplateStore(defaults: nil)
        let global = FileViewConfiguration(kind: .board, columns: [.modified], filter: FileViewFilter(text: "global"))
        let automatic = FileViewTemplate(name: "自动", fields: FileViewOverrides(
            kind: .grid, columns: [.kind], filter: FileViewFilter(text: "auto")
        ))
        let manual = FileViewTemplate(name: "手动", fields: FileViewOverrides(kind: .gallery, columns: [.size]))
        try store.save(automatic)
        try store.save(manual)
        try store.saveRule(DirectoryViewRule(overrides: FileViewOverrides(kind: .compact, columns: [.modified])), for: parent)
        let sort = SortSpec(keys: [.desc(.size)])
        try store.saveRule(DirectoryViewRule(overrides: FileViewOverrides(sort: sort)), for: SampleDirectorySource.projects)
        try store.saveRule(DirectoryViewRule(overrides: FileViewOverrides(columns: []), templateID: manual.id), for: child)
        var expected = FileViewConfiguration(kind: .gallery, columns: [], sort: sort, filter: FileViewFilter(text: "auto"))
        #expect(store.resolvedView(for: child, automaticTemplateID: automatic.id, global: global) == expected)
        #expect(store.resolvedView(for: child, global: global).filter == global.filter)
        try store.remove(manual.id)
        expected.kind = .compact
        #expect(store.resolvedView(for: child, automaticTemplateID: automatic.id, global: global) == expected)
        try store.saveRule(DirectoryViewRule(), for: parent)
        expected.kind = .grid
        #expect(store.resolvedView(for: child, automaticTemplateID: automatic.id, global: global) == expected)
        try store.remove(automatic.id)
        expected.kind = .board
        expected.filter = global.filter
        #expect(store.resolvedView(for: child, automaticTemplateID: automatic.id, global: global) == expected)
        #expect(throws: ViewTemplateStore.Problem.missing) { try store.exportTemplate(manual.id) }
    }

    @Test func cyclicParentsStopWithoutLosingExplicitResetsOrLowerLayers() throws {
        let store = ViewTemplateStore(defaults: nil)
        let parentFields = FileViewOverrides(kind: .grid, filter: FileViewFilter(text: "old"),
                                             group: GroupSpec(levels: [.asc(.kind)]))
        try store.saveRule(DirectoryViewRule(overrides: parentFields), for: parent)
        let resets = FileViewOverrides(filter: FileViewFilter(), group: GroupSpec.none)
        try store.saveRule(DirectoryViewRule(overrides: resets, templateID: UUID()), for: child)
        let global = FileViewConfiguration(columns: [.modified])
        var visits: [BrowserLocation] = []
        let result = store.resolvedView(for: child, global: global) { location in
            visits.append(location)
            return location == child ? parent : child
        }
        #expect(visits == [child, parent])
        #expect(result == FileViewConfiguration(kind: .grid, columns: [.modified]))
        #expect(store.resolvedView(for: child, parentOf: { $0 }) == FileViewConfiguration())
    }

    @Test func exchangeCarriesOnlyOneTemplateAndPreservesSparseFields() throws {
        let store = ViewTemplateStore(defaults: nil)
        let other = ViewTemplateStore(defaults: nil)
        let template = FileViewTemplate(name: "原片", fields: FileViewOverrides(
            columns: [], sort: SortSpec(keys: [.desc(.size), .asc(.name())]), group: GroupSpec.none
        ))
        try store.save(template)
        try store.save(FileViewTemplate(name: "私人", fields: FileViewOverrides(kind: .map)))
        try store.saveRule(DirectoryViewRule(overrides: FileViewOverrides(filter: FileViewFilter(text: "private")),
                                             templateID: template.id), for: parent)
        let data = try store.exportTemplate(template.id)
        var document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(document.keys) == ["version", "template"])
        var payload = try #require(document["template"] as? [String: Any])
        payload["name"] = " 原片 "
        document["template"] = payload
        let padded = try JSONSerialization.data(withJSONObject: document)
        #expect(try other.importTemplate(padded) == template)
        #expect(other.templates == [template])
        #expect(other.rule(for: parent) == DirectoryViewRule())
        try other.saveRule(DirectoryViewRule(templateID: template.id), for: parent)
        let global = FileViewConfiguration(kind: .gallery, group: GroupSpec(levels: [.asc(.kind)]))
        let resolved = other.resolvedView(for: child, global: global)
        #expect(resolved.kind == .gallery)
        #expect(resolved.columns.isEmpty)
        #expect(resolved.group == .none)
        #expect(resolved.sort == template.fields.sort)
        #expect(resolved.filter.text.isEmpty)
    }

    @Test func invalidImportsAndConflictsLeaveExistingTemplatesIntact() throws {
        let store = ViewTemplateStore(defaults: nil)
        let template = FileViewTemplate(name: "文件", fields: FileViewOverrides(kind: .list))
        try store.save(template)
        let data = try store.exportTemplate(template.id)
        let recipient = ViewTemplateStore(defaults: nil)
        #expect(try recipient.importTemplate(data) == template)
        #expect(throws: ViewTemplateStore.Problem.duplicate) { try store.importTemplate(data) }
        #expect(throws: ViewTemplateStore.Problem.invalid) { try store.importTemplate(Data("invalid".utf8)) }
        var document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        document["version"] = 99
        let future = try JSONSerialization.data(withJSONObject: document)
        #expect(throws: ViewTemplateStore.Problem.invalid) { try store.importTemplate(future) }
        let duplicate = SortKeySpec.asc(.name())
        let invalid = FileViewTemplate(name: "异常", fields: FileViewOverrides(sort: SortSpec(keys: [duplicate, duplicate])))
        document["version"] = 1
        document["template"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(invalid))
        let bad = try JSONSerialization.data(withJSONObject: document)
        #expect(throws: ViewTemplateStore.Problem.invalid) { try store.importTemplate(bad) }
        #expect(store.templates == [template])
    }

    @Test func invalidRulesAndDamagedStorageCannotOverwriteData() throws {
        let suite = "ViewTemplateTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ViewTemplateStore(defaults: defaults)
        let rule = DirectoryViewRule(overrides: FileViewOverrides(filter: FileViewFilter(syntax: -1)))
        #expect(throws: ViewTemplateStore.Problem.invalid) { try store.saveRule(rule, for: self.child) }
        let original = Data("damaged".utf8)
        defaults.set(original, forKey: "FolioViewTemplates.v1")
        let damaged = ViewTemplateStore(defaults: defaults)
        #expect(!damaged.isReadable)
        let template = FileViewTemplate(name: "文档", fields: FileViewOverrides(kind: .compact))
        #expect(throws: ViewTemplateStore.Problem.unreadable) { try damaged.save(template) }
        #expect(defaults.data(forKey: "FolioViewTemplates.v1") == original)
    }
}
