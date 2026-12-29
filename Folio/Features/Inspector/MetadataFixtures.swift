#if DEBUG
import Foundation

/// Declarative fixtures for UI tests that need existing fields before opening the window.
private struct MetadataFixture: Decodable {
    struct Field: Decodable {
        let key: String
        let title: String
        let type: AttributeValueType
        let options: [String]?
        let readOnly: Bool?
        let formula: String?
        let project: Bool?
        let ranges: [String: [String]]?
    }

    let project: String?
    let predicate: String?
    let fields: [Field]
    let tags: [String]?
}

extension FileInformation {
    func seedTestDataIfNeeded() throws {
        guard FolioConfiguration.isTesting else { return }
        let url = root.appending(path: "metadata-fixture.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let fixture = try JSONDecoder().decode(MetadataFixture.self, from: Data(contentsOf: url))
        try change { state in
            let projectID = String(repeating: "a", count: 32)
            if let title = fixture.project {
                let record = FolioCollectionRecord.with {
                    $0.id = projectID
                    $0.name = title
                    if let predicate = fixture.predicate { $0.predicateJson = predicate }
                }
                state.albums.append(Album(record: record))
            }
            for field in fixture.fields {
                let id = Catalog.id()
                let scope: AttributeScope = field.project == true ? .collectionMember(collectionID: projectID) : .global
                let options = (field.options ?? []).enumerated().map {
                    AttributeOptionRecord(id: Catalog.id(), attributeID: id, label: $0.element, manualOrder: Int64($0.offset))
                }
                state.definitions.append(.init(id: id, instanceID: source.instanceID, scope: scope, fieldKey: field.key,
                                               label: field.title, valueType: field.type, readOnly: field.readOnly ?? false,
                                               options: options, formulaExpression: field.formula))
                for (name, dates) in field.ranges ?? [:] where dates.count == 2 {
                    let file = try LocalFiles.resource(at: FolioConfiguration.initialDirectory.appending(path: name), source: source)
                    let key = state.identify(file)
                    state.files[key]?.fields.append(.init(scope: scope, fieldKey: field.key, version: 1,
                                                          value: .range(start: dates[0], end: dates[1]), updatedAt: .now))
                }
            }
            for name in fixture.tags ?? [] { state.tags[Catalog.id()] = name }
        }
        try FileManager.default.removeItem(at: url)
    }
}
#endif
