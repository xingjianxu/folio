import Foundation
import Testing
@testable import Folio

@MainActor
struct InspectorFormulaTests {
    @Test(.timeLimit(.minutes(1)))
    func liveInspectorRecomputesReadOnlyValuesAndReportsFieldErrors() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "q\(UUID().uuidString.prefix(8))")
        let directory = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try Data("photo".utf8).write(to: directory.appending(path: "Photo.jpg"))
        let context = FolioContext(dataDirectory: data, initialDirectory: directory)
        let source = LocalDirectorySource(context: context)
        let listing = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
        let resource = try #require(listing.items.first?.resource)
        let keys = [resource.id.objectID]

        let writer = LocalAttributeRepository(context: context)
        let reader = LocalAttributeRepository(context: context)
        _ = try await writer.load([resource], projectScope: nil)
        let session = AttributeSession(repository: writer)
        #expect(await session.applyField("rating", value: .rating(3), to: keys))

        try await writer.saveFormula(scope: .global, definition: nil, label: "Double", expression: #"field("rating") * 2"#)
        try await writer.saveFormula(scope: .global, definition: nil, label: "Error", expression: "7 / 0")
        let cursor = try await reader.load([resource], projectScope: nil)
        let double = try #require(reader.definition(scope: .global, fieldKey: "formula.Double"))
        let invalid = try #require(reader.definition(scope: .global, fieldKey: "formula.Error"))
        #expect(double.readOnly)
        #expect(double.description == nil)
        #expect(double.formulaExpression == #"field("rating") * 2"#)
        #expect(reader.formulaOutput(attributeID: double.id, itemKeys: keys) == .value(6))
        #expect(reader.formulaOutput(attributeID: invalid.id, itemKeys: keys) == .error("不能除以零"))
        #expect(reader.readValues(itemKeys: keys, scope: .global)[keys[0]]?["formula.Double"] == nil)

        #expect(await session.applyField("rating", value: .rating(5), to: keys))
        // Start at an earlier cursor to exercise replay as well as the same reload path
        // the live inspector uses for a change from a second window.
        try await reader.observe(after: cursor)
        _ = try await reader.load([resource], projectScope: nil)
        #expect(reader.formulaOutput(attributeID: double.id, itemKeys: keys) == .value(10))
        try await writer.saveFormula(scope: .global, definition: double, label: "Double", expression: #"field("formula.Double")"#)
        _ = try await reader.load([resource], projectScope: nil)
        #expect(reader.formulaOutput(attributeID: double.id, itemKeys: keys) == .error("字段存在循环依赖"))
        await #expect(throws: InformationError.self) {
            try await writer.saveFormula(scope: .global, definition: double, label: "Stale", expression: "1")
        }
    }
}
