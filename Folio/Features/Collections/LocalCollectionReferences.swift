import Foundation

extension LocalCollections {
    func create(name: String, workspaceID: UUID?, from references: [SavedResource]) async throws -> String {
        var input = CollectionEdit.CreateWithReferences()
        input.collection.name = name
        if let workspaceID { input.collection.workspaceID = workspaceID.uuidString }
        input.files = references.map(\.reference)
        return try await edit(.createWithReferences(input))
    }
}
