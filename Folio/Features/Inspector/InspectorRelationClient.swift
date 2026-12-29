import Foundation

struct InspectorRelationTargetKey: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case file
        case collection
    }

    let kind: Kind
    let id: String
    var identifier: String { "\(kind.rawValue):\(id)" }

    init(kind: Kind, id: String) {
        self.kind = kind
        self.id = id
    }

    init?(identifier: String) {
        let parts = identifier.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let kind = Kind(rawValue: String(parts[0])),
              parts[1].utf8.count == 32,
              parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        self.init(kind: kind, id: String(parts[1]))
    }
}

@MainActor
struct InspectorRelationClient {
    let context: FolioContext
    let source: FolioSourceKey
    var relinks: InspectorRelinkClient { InspectorRelinkClient(context: context, source: source) }

    func define(scope: AttributeScope, label: String) async throws -> AttributeDefinitionRecord {
        try await context.information.defineRelation(scope, label: label)
    }

    func register(_ resource: FolioResource) async throws -> InspectorRelationTargetKey {
        guard resource.id.source == source else { throw InspectorFailure.invalidReply }
        return try await context.information.register(LocalFiles.url(resource.address), expected: resource.id)
    }

    func register(_ url: URL) async throws -> InspectorRelationTargetKey {
        try await context.information.register(url)
    }

    func resolve(_ key: InspectorRelationTargetKey) async throws -> FolioInspectorRelationTarget {
        let result = try await context.information.relations(targets: [key.identifier], backlinks: nil)
        guard let value = result.targets.first else { throw InspectorFailure.unavailable }
        return value
    }

    func backlinks(_ key: InspectorRelationTargetKey) async throws -> FolioInspectorRelationSnapshot {
        try await context.information.relations(targets: [], backlinks: key.identifier)
    }
}

extension Catalog {
    func target(_ key: InspectorRelationTargetKey) -> FolioInspectorRelationTarget {
        var result = FolioInspectorRelationTarget()
        result.key = key.identifier
        switch key.kind {
        case .collection:
            result.name = albums.first(where: { $0.record.id == key.id })?.record.name ?? ""
        case .file:
            if let file = current(key.id) {
                result.resource = file
                result.name = file.displayName
            }
        }
        return result
    }

    func validateLabel(_ value: String, scope: AttributeScope, replacing: String? = nil) throws -> String {
        let label = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.utf8.count <= 192, !label.utf8.contains(0) else { throw InformationError.invalid }
        if case .collectionMember(let id) = scope, !albums.contains(where: { $0.record.id == id }) {
            throw InformationError.unavailable
        }
        guard !definitions.contains(where: { $0.id != replacing && $0.scope == scope && $0.label == label }) else {
            throw InformationError.duplicates
        }
        return label
    }
}

extension FileInformation {
    func defineRelation(_ scope: AttributeScope, label: String) throws -> AttributeDefinitionRecord {
        try change { state in
            let name = try state.validateLabel(label, scope: scope)
            let definition = AttributeDefinitionRecord(id: Catalog.id(), instanceID: source.instanceID,
                                                       scope: scope, fieldKey: "relation." + name, label: name, valueType: .relation)
            state.definitions.append(definition)
            return definition
        }
    }

    func register(_ url: URL, expected: FolioResourceID? = nil) throws -> InspectorRelationTargetKey {
        guard url.isFileURL else { throw InformationError.invalid }
        let current = try LocalFiles.resource(at: url, source: source)
        guard expected == nil || current.id == expected, current.capabilities.read else { throw InformationError.stale }
        return try change { state in InspectorRelationTargetKey(kind: .file, id: state.identify(current)) }
    }

    func relations(targets: [String], backlinks: String?) throws -> FolioInspectorRelationSnapshot {
        try open()
        var result = FolioInspectorRelationSnapshot()
        result.targets = try targets.map { value in
            guard let key = InspectorRelationTargetKey(identifier: value) else { throw InformationError.invalid }
            return catalog.target(key)
        }
        guard let backlinks, let key = InspectorRelationTargetKey(identifier: backlinks) else { return result }
        for id in catalog.files.keys.sorted() {
            for field in catalog.files[id]?.fields ?? [] {
                guard field.value == .relation(key), catalog.isVisible(field.scope, for: id),
                      let definition = catalog.definitions.first(where: { $0.scope == field.scope && $0.fieldKey == field.fieldKey }) else { continue }
                if result.backlinks.count >= 128 {
                    result.hasMoreBacklinks = true
                    return result
                }
                result.backlinks.append(.with {
                    $0.source = catalog.target(.init(kind: .file, id: id))
                    $0.fieldLabel = definition.label
                    $0.scope = field.scope
                })
            }
        }
        return result
    }
}
