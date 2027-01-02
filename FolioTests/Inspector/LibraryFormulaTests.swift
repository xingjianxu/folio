import Foundation
import Testing
@testable import Folio

@MainActor
struct LibraryFormulaTests {
    @Test func cachedFormulaAndRuleEvaluateTrackedUntrackedAndCollectionRelationsAndInvalidateOnEdit() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "formula-cache-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "items")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let untrackedURL = folder.appending(path: "untracked.txt")
        let trackedAURL = folder.appending(path: "report-a.txt")
        let trackedBURL = folder.appending(path: "report-b.txt")
        try Data("u".utf8).write(to: untrackedURL)
        try Data("a".utf8).write(to: trackedAURL)
        try Data("b".utf8).write(to: trackedBURL)

        let context = FolioContext(dataDirectory: root.appending(path: "data"), initialDirectory: folder)
        let info = context.information
        let untracked = try LocalFiles.resource(at: untrackedURL, source: context.source)
        let trackedA = try LocalFiles.resource(at: trackedAURL, source: context.source)
        let trackedB = try LocalFiles.resource(at: trackedBURL, source: context.source)

        try await info.saveFormula(scope: .global, replacing: nil, label: "Const", expression: "2 + 3 * 4")
        let untrackedSnap = try await info.attributes([untracked], project: nil)
        let constDef = try #require(untrackedSnap.definitions.first { $0.fieldKey == "formula.Const" })
        #expect(untrackedSnap.formulas[untracked.id.objectID]?[constDef.id] == .value(14))
        #expect(await info.catalog.files.isEmpty)

        // Editing formula invalidates cached AST immediately.
        try await info.saveFormula(scope: .global, replacing: constDef, label: "Const", expression: "(2 + 3) * 4")
        let refreshedSnap = try await info.attributes([untracked], project: nil)
        #expect(refreshedSnap.formulas[untracked.id.objectID]?[constDef.id] == .value(20))

        // Dynamic collection rule + relation count/sum formulas.
        let collections = LocalCollections(context: context)
        let albumID = try await collections.create(name: "Reports")
        try await collections.setRule(#"{"version":1,"predicate":{"op":"name","mode":"contains","value":"report-"}}"#, for: albumID)
        let relDef = try await info.defineRelation(.global, label: "Group")
        try await info.saveFormula(scope: .global, replacing: nil, label: "Count", expression: #"count("relation.Group")"#)
        try await info.saveFormula(scope: .global, replacing: nil, label: "Sum", expression: #"sum("relation.Group", "rating")"#)

        let albumTarget = InspectorRelationTargetKey(kind: .collection, id: albumID)
        let ids = try await info.change { @Sendable state -> (String, String) in
            let idA = state.identify(trackedA)
            let idB = state.identify(trackedB)
            state.updateRecord(idA) {
                $0.fields = [
                    .init(scope: .global, fieldKey: "rating", version: 1, value: .rating(4), updatedAt: .now),
                    .init(scope: .global, fieldKey: relDef.fieldKey, version: 1, value: .relation(albumTarget), updatedAt: .now)
                ]
            }
            state.updateRecord(idB) {
                $0.fields = [
                    .init(scope: .global, fieldKey: "rating", version: 1, value: .rating(5), updatedAt: .now)
                ]
            }
            return (idA, idB)
        }
        #expect(try await collections.get(albumID).members.map(\.folioID).sorted() == [ids.0, ids.1].sorted())

        let snap = try await info.attributes([trackedA], project: nil)
        let countDef = try #require(snap.definitions.first { $0.fieldKey == "formula.Count" })
        let sumDef = try #require(snap.definitions.first { $0.fieldKey == "formula.Sum" })
        #expect(snap.formulas[trackedA.id.objectID]?[countDef.id] == .value(2))
        #expect(snap.formulas[trackedA.id.objectID]?[sumDef.id] == .value(9))
    }
}
