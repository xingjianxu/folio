import Foundation

struct AttributeSnapshot: Sendable {
    var revision: UInt64
    var definitions: [AttributeDefinitionRecord]
    var projectAvailable: Bool
    var identities = [String: String]()
    var resources = [String: FolioResource]()
    var values = [String: [AttributeScope: [String: AttributeFieldState]]]()
    var formulas = [String: [String: InspectorFormulaOutput]]()
}

@MainActor
final class LocalAttributeRepository: AttributeRepository {
    private let information: FileInformation
    let instanceID: String
    private var snapshot = AttributeSnapshot(revision: 0, definitions: [], projectAvailable: false)
    var projectAvailable: Bool { snapshot.projectAvailable }

    init(context: FolioContext) {
        information = context.information
        instanceID = context.instanceID
    }

    func load(_ resources: [FolioResource], projectScope: AttributeScope?) async throws -> UInt64 {
        let next = try await information.attributes(resources, project: projectScope)
        try Task.checkCancellation()
        snapshot = next
        return next.revision
    }

    func observe(after cursor: UInt64) async throws {
        for await _ in await information.changes(after: cursor) {
            try Task.checkCancellation()
            return
        }
        try Task.checkCancellation()
    }

    func formulaOutput(attributeID: String, itemKeys: [String]) -> InspectorFormulaOutput? {
        let results = itemKeys.compactMap { snapshot.formulas[$0]?[attributeID] }
        guard results.count == itemKeys.count, let first = results.first else { return nil }
        if results.allSatisfy({ $0 == first }) { return first }
        return .mixed(hasErrors: results.contains(where: \.isError))
    }

    func saveFormula(scope: AttributeScope, definition: AttributeDefinitionRecord?, label: String, expression: String) async throws {
        try await information.saveFormula(scope: scope, replacing: definition, label: label, expression: expression)
    }

    func folioID(forItemKey key: String) -> String? { snapshot.identities[key] }

    func hasLoadedItem(forKey key: String) -> Bool {
        snapshot.resources[key] != nil || snapshot.identities[key] != nil
    }

    func installDefinition(_ definition: AttributeDefinitionRecord) throws {
        guard instanceID == definition.instanceID else { throw InspectorFailure.invalidReply }
        if !snapshot.definitions.contains(where: { $0.id == definition.id }) { snapshot.definitions.append(definition) }
    }

    func listDefinitions(scope: AttributeScope?) -> [AttributeDefinitionRecord] {
        snapshot.definitions.filter { scope == nil || $0.scope == scope }
    }

    func definition(scope: AttributeScope, fieldKey: String) -> AttributeDefinitionRecord? {
        snapshot.definitions.first { $0.scope == scope && $0.fieldKey == fieldKey }
    }

    func readValues(itemKeys: [String], scope: AttributeScope) -> [String: [String: AttributeFieldState]] {
        Dictionary(uniqueKeysWithValues: Set(itemKeys).map { ($0, snapshot.values[$0]?[scope] ?? [:]) })
    }

    func patchValuesBatch(_ patches: [AttributeBatchItemPatch]) async throws -> AttributeBatchPatchResult {
        let ids = snapshot.identities
        let resources = snapshot.resources
        let (result, resolvedIDs) = try await information.patch(patches, identities: ids, resources: resources)
        func matchesCurrentTarget(_ key: String) -> Bool {
            if let originalID = ids[key] {
                return snapshot.identities[key] == originalID
            }
            return snapshot.resources[key] != nil &&
                (snapshot.identities[key] == nil || snapshot.identities[key] == resolvedIDs[key])
        }
        for (key, id) in resolvedIDs where matchesCurrentTarget(key) && snapshot.identities[key] == nil {
            snapshot.identities[key] = id
        }
        func merge(_ key: String, _ field: AttributeFieldState) {
            let current = snapshot.values[key]?[field.scope]?[field.fieldKey]
            guard matchesCurrentTarget(key), field.version > current?.version ?? 0 else { return }
            snapshot.values[key, default: [:]][field.scope, default: [:]][field.fieldKey] = field
        }
        switch result {
        case .applied(let updates):
            for (key, fields) in updates { for field in fields { merge(key, field) } }
        case .conflict(let conflicts):
            for conflict in conflicts {
                if let field = conflict.current { merge(conflict.itemKey, field) }
            }
        }
        return result
    }

    func simulateExternalUpdate(itemKey: String, scope: AttributeScope, fieldKey: String, value: AttributeValue?) throws {
        throw InspectorFailure.unavailable
    }
}

enum InspectorFailure: Error, LocalizedError {
    case invalidReply, unavailable

    var errorDescription: String? {
        switch self {
        case .invalidReply: "无效的属性数据"
        case .unavailable: "文件或属性不可用"
        }
    }
}

extension FileInformation {
    // A header menu only needs definitions. Don't register a new file, write
    // values or evaluate formulas just because someone right-clicked a column.
    func listColumnFields(for sample: FolioResource, project: AttributeScope?) throws -> [AttributeDefinitionRecord] {
        try open()
        let current = try resource(.with { $0.id = sample.id; $0.address = sample.address })
        guard current.capabilities.read else { throw InformationError.unavailable }
        let available = project.map { scope in
            catalog.folioID(for: current.id).map { catalog.isVisible(scope, for: $0) } ?? false
        } ?? false
        return catalog.definitions.filter { $0.scope == .global || (available && project == $0.scope) }
    }

    /// Purely read-only: verifies resources and looks up existing identities
    /// without inserting untracked files or writing to SQLite.
    func attributes(_ resources: [FolioResource], project: AttributeScope?) throws -> AttributeSnapshot {
        try open()
        var verifiedResources = [String: FolioResource]()
        var ids = [String: String]()
        verifiedResources.reserveCapacity(resources.count)
        for listed in resources {
            let reference = FolioActionSource.with { $0.id = listed.id; $0.address = listed.address }
            let current = try resource(reference)
            let key = current.id.objectID
            verifiedResources[key] = current
            if let existingID = catalog.folioID(for: current.id) {
                ids[key] = existingID
            }
        }
        let available = project.map { scope in
            verifiedResources.keys.allSatisfy { key in
                ids[key].map { catalog.isVisible(scope, for: $0) } ?? false
            }
        } ?? false
        let definitions = catalog.definitions.filter { $0.scope == .global || (available && project == $0.scope) }
        var result = AttributeSnapshot(revision: revision, definitions: definitions, projectAvailable: available)
        result.identities = ids
        result.resources = verifiedResources
        var formulaCache = FormulaEvaluationCache()
        for (key, id) in ids {
            if let resource = verifiedResources[key] {
                formulaCache.current[id] = resource
            }
        }
        let formulaDefinitions = definitions.filter { $0.valueType == .formula }
        for key in verifiedResources.keys {
            let id = ids[key]
            if let id, let file = catalog.files[id] {
                for field in file.fields where field.scope == .global || (available && project == field.scope) {
                    result.values[key, default: [:]][field.scope, default: [:]][field.fieldKey] = field
                }
            }
            for formula in formulaDefinitions {
                result.formulas[key, default: [:]][formula.id] = catalog.evaluate(formula, file: id, cache: &formulaCache)
            }
        }
        return result
    }

    func patch(
        _ patches: [AttributeBatchItemPatch],
        identities: [String: String],
        resources: [String: FolioResource] = [:]
    ) throws -> (AttributeBatchPatchResult, [String: String]) {
        try open()
        guard !patches.isEmpty else { throw AttributeRepositoryError.emptyUpdate }
        enum Target {
            case tracked(id: String, file: FileRecord)
            case untracked(FolioResource)
        }
        var changes: [(itemKey: String, target: Target, fields: [AttributeFieldState])] = []
        var conflicts: [AttributeFieldConflict] = []
        var resolvedIDs: [String: String] = [:]
        var visitedIDs = Set<String>()
        var visitedResources = Set<FolioResourceID>()
        for patch in patches {
            guard !patch.updates.isEmpty else { throw InformationError.stale }
            let target: Target
            if let id = identities[patch.itemKey] {
                guard let file = catalog.files[id],
                      catalog.current(id)?.id.objectID == patch.itemKey,
                      visitedIDs.insert(id).inserted else { throw InformationError.stale }
                target = .tracked(id: id, file: file)
            } else if let listed = resources[patch.itemKey] {
                let reference = FolioActionSource.with { $0.id = listed.id; $0.address = listed.address }
                let current = try resource(reference)
                guard current.id.objectID == patch.itemKey else { throw InformationError.stale }
                if let existingID = catalog.folioID(for: current.id), let file = catalog.files[existingID] {
                    guard visitedIDs.insert(existingID).inserted else { throw InformationError.stale }
                    resolvedIDs[patch.itemKey] = existingID
                    target = .tracked(id: existingID, file: file)
                } else {
                    guard visitedResources.insert(current.id).inserted else { throw InformationError.stale }
                    target = .untracked(current)
                }
            } else {
                throw InformationError.stale
            }

            var fields: [AttributeFieldState] = []
            for update in patch.updates {
                let key = update.fieldKey
                guard let def = catalog.definition(scope: update.scope, fieldKey: key) else {
                    throw InformationError.unavailable
                }
                let visible: Bool
                let old: AttributeFieldState?
                switch target {
                case let .tracked(id, file):
                    visible = catalog.isVisible(update.scope, for: id)
                    old = file.field(key, update.scope)
                case .untracked:
                    visible = update.scope == .global
                    old = nil
                }
                guard visible else { throw InformationError.unavailable }
                guard !def.readOnly, def.valueType != .formula else {
                    throw AttributeRepositoryError.readOnly(fieldKey: key, label: def.label)
                }
                guard !fields.contains(where: { $0.scope == update.scope && $0.fieldKey == key }) else {
                    throw AttributeRepositoryError.duplicateFieldUpdate(fieldKey: key)
                }
                let value = try update.value.map { try AttributeValueValidator.validate($0, definition: def) }
                if case .relation(let relationTarget) = value, catalog.target(relationTarget).name.isEmpty {
                    throw InformationError.stale
                }
                if (old?.version ?? 0) != update.expectedVersion {
                    conflicts.append(.init(itemKey: patch.itemKey, scope: update.scope, fieldKey: key,
                                             expectedVersion: update.expectedVersion, current: old))
                }
                guard update.expectedVersion < UInt64.max else { throw InformationError.invalid }
                fields.append(.init(scope: update.scope, fieldKey: key, version: update.expectedVersion + 1,
                                    value: value, updatedAt: .now))
            }
            changes.append((patch.itemKey, target, fields))
        }
        if !conflicts.isEmpty { return (.conflict(conflicts), resolvedIDs) }
        var applied: [(itemKey: String, fields: [AttributeFieldState])] = []
        try change { state in
            for (key, target, fields) in changes {
                let id: String
                switch target {
                case let .tracked(existingID, _):
                    id = existingID
                case let .untracked(current):
                    id = state.identify(current)
                    resolvedIDs[key] = id
                }
                state.updateRecord(id) { file in
                    for field in fields {
                        file.fields.removeAll { $0.scope == field.scope && $0.fieldKey == field.fieldKey }
                        file.fields.append(field)
                    }
                }
                applied.append((key, fields))
            }
        }
        return (.applied(applied), resolvedIDs)
    }
}
