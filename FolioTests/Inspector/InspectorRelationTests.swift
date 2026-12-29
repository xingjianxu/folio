import Foundation
import Testing
@testable import Folio

@MainActor
struct InspectorRelationTests {
    @Test func typedTargetsRoundTripThroughInspectorAndCollections() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "r\(UUID().uuidString.prefix(8))")
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let targetURL = initial.appending(path: "target.txt")
        try Data("origin".utf8).write(to: initial.appending(path: "origin.txt"))
        try Data("target".utf8).write(to: targetURL)
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let source = context.source
        let directorySource = LocalDirectorySource(context: context)
        let directory = try await directorySource.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
        let origin = try #require(directory.items.first(where: { $0.name == "origin.txt" })?.resource)
        let listedTarget = try #require(directory.items.first(where: { $0.name == "target.txt" })?.resource)
        let repository = LocalAttributeRepository(context: context)
        _ = try await repository.load([origin], projectScope: nil)
        let session = AttributeSession(repository: repository)
        let relations = InspectorRelationClient(context: context, source: source)
        let file = try await relations.register(listedTarget)
        #expect(try await relations.register(targetURL) == file)
        #expect(InspectorRelationTargetKey(identifier: file.identifier) == file)
        #expect(InspectorRelationTargetKey(identifier: "file:/tmp/target.txt") == nil)

        let collections = LocalCollections(context: context)
        var create = CollectionEdit.Create()
        create.name = "Relation album"
        let collectionID = try await collections.edit(.create(create))
        let album = InspectorRelationTargetKey(kind: .collection, id: collectionID)
        let keys = [origin.id.objectID]
        for (title, target) in [("Source image", file), ("Project album", album)] {
            let definition = try await relations.define(scope: .global, label: title)
            try repository.installDefinition(definition)
            session.refreshSnapshot()
            #expect(await session.applyField(definition.fieldKey, value: .relation(target), to: keys))
            let backlinks = try await relations.backlinks(target)
            #expect(backlinks.backlinks.map(\.fieldLabel) == [title])
            #expect(backlinks.backlinks.first?.source.name == "origin.txt")
        }
        let target = try await relations.resolve(file)
        #expect(target.resource == listedTarget)
        #expect(try await relations.resolve(album).name == "Relation album")

        try files.removeItem(at: targetURL)
        _ = try await collections.edit(.delete(true), collectionID: collectionID)
        let missingFile = try await relations.resolve(file)
        let missingAlbum = try await relations.resolve(album)
        #expect(missingFile.name.isEmpty && !missingFile.hasResource)
        #expect(missingAlbum.name.isEmpty && !missingAlbum.hasResource)
        _ = try await repository.load([origin], projectScope: nil)
        #expect(session.selectionValue(for: "relation.Source image", itemKeys: keys) == .single(.relation(file)))
        #expect(session.selectionValue(for: "relation.Project album", itemKeys: keys) == .single(.relation(album)))
        #expect(files.fileExists(atPath: initial.appending(path: "origin.txt").path))
    }
}
