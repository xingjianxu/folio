import Foundation
import Testing
@testable import Folio

@MainActor
struct LocalTagRulesTests {
    @Test func realRuleScopesAndReadsBackLocalAssignments() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "t\(UUID().uuidString.prefix(8))")
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        for name in ["Brief.DOCX", "Outside.docx", "Notes.txt"] {
            try Data(name.utf8).write(to: initial.appending(path: name))
        }
        try files.createDirectory(at: initial.appending(path: "Folder.docx"), withIntermediateDirectories: false)
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let initialLocation = context.initialLocation
        let source = LocalDirectorySource(context: context)
        let page = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
        #expect(LocalTagRules.sources(in: page.items).count == 3)
        let scope = LocalTagRules.sources(in: page.items.filter { $0.name != "Outside.docx" })
        let service = LocalTagRules(context: context, instanceID: initialLocation.source.instanceID)
        let target = try await service.createTarget("交付")
        #expect(try await service.targets().map(\.tagID) == [target.tagID])

        var rule = FolioTagRuleRequest()
        rule.instanceID = service.instanceID
        rule.tagID = target.tagID
        rule.files = scope
        rule.matchKind = .extensionEquals
        rule.matchText = ".docx"
        let disabled = try await service.preview(rule)
        #expect(disabled.matches.isEmpty)
        #expect(try await service.apply(rule, reviewed: disabled).changedAssignments == 0)
        rule.enabled = true

        let preview = try await service.preview(rule)
        #expect(preview.matches.map(\.displayName) == ["Brief.DOCX"])
        #expect(preview.matches.map(\.alreadyTagged) == [false])
        #expect(try await service.apply(rule, reviewed: preview).changedAssignments == 1)
        let refreshed = try await service.preview(rule)
        #expect(refreshed.matches.map(\.alreadyTagged) == [true])
        let retry = try await service.apply(rule, reviewed: refreshed)
        #expect(retry.changedAssignments == 0)
        #expect(retry.unchangedAssignments == 1)
        #expect(try await service.targets().map(\.usageCount) == [1])
        #expect(try String(contentsOf: initial.appending(path: "Brief.DOCX"), encoding: .utf8) == "Brief.DOCX")
    }
}
