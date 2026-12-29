import Foundation

/// Persistence boundary for attribute definitions and field-level typed updates.
/// Samples use an in-memory store. Live sessions keep a snapshot of the local library.
@MainActor
protocol AttributeRepository: AnyObject {
    var instanceID: String { get }

    func listDefinitions(scope: AttributeScope?) -> [AttributeDefinitionRecord]
    func definition(scope: AttributeScope, fieldKey: String) -> AttributeDefinitionRecord?
    func readValues(itemKeys: [String], scope: AttributeScope) -> [String: [String: AttributeFieldState]]
    func patchValuesBatch(_ patches: [AttributeBatchItemPatch]) async throws -> AttributeBatchPatchResult

    /// Test/simulation hook that advances a persisted field out-of-band so stale
    /// drafts can exercise optimistic-concurrency conflict recovery.
    func simulateExternalUpdate(
        itemKey: String,
        scope: AttributeScope,
        fieldKey: String,
        value: AttributeValue?
    ) throws
}

/// Atomic in-memory implementation for previews and samples.
final class InMemoryAttributeRepository: AttributeRepository {
    let instanceID: String
    private var definitions: [String: AttributeDefinitionRecord] = [:]
    private var definitionOrder: [String] = []
    /// Keyed by `itemKey` -> `scope.canonicalKey` -> `fieldKey` -> `AttributeFieldState`
    private var values: [String: [String: [String: AttributeFieldState]]] = [:]

    init(instanceID: String = "local") {
        self.instanceID = instanceID
    }

    func define(_ definition: AttributeDefinitionRecord) {
        let key = Self.definitionKey(scope: definition.scope, fieldKey: definition.fieldKey)
        if definitions[key] == nil {
            definitionOrder.append(key)
        }
        definitions[key] = definition
    }

    func listDefinitions(scope: AttributeScope?) -> [AttributeDefinitionRecord] {
        definitionOrder.compactMap { key in
            guard let def = definitions[key] else { return nil }
            if let scope, def.scope != scope { return nil }
            return def
        }
    }

    func definition(scope: AttributeScope, fieldKey: String) -> AttributeDefinitionRecord? {
        definitions[Self.definitionKey(scope: scope, fieldKey: fieldKey)]
    }

    func readValues(itemKeys: [String], scope: AttributeScope) -> [String: [String: AttributeFieldState]] {
        var result: [String: [String: AttributeFieldState]] = [:]
        let scopeKey = scope.canonicalKey
        for itemKey in itemKeys {
            result[itemKey] = values[itemKey]?[scopeKey] ?? [:]
        }
        return result
    }

    func patchValuesBatch(_ patches: [AttributeBatchItemPatch]) throws -> AttributeBatchPatchResult {
        guard !patches.isEmpty else {
            throw AttributeRepositoryError.emptyUpdate
        }

        // Pre-validate every item and update before mutating state (all-or-nothing).
        var validatedPatches: [(itemKey: String, updates: [(AttributeDefinitionRecord, AttributeFieldUpdate, AttributeValue?)])] = []
        var conflicts: [AttributeFieldConflict] = []
        var seenItems = Set<String>()

        for patch in patches {
            guard seenItems.insert(patch.itemKey).inserted else {
                throw AttributeRepositoryError.duplicateFieldUpdate(fieldKey: patch.itemKey)
            }
            guard !patch.updates.isEmpty else {
                throw AttributeRepositoryError.emptyUpdate
            }
            var seenFields = Set<String>()
            var prepared: [(AttributeDefinitionRecord, AttributeFieldUpdate, AttributeValue?)] = []
            for update in patch.updates {
                let composite = "\(update.scope.canonicalKey)\0\(update.fieldKey)"
                guard seenFields.insert(composite).inserted else {
                    throw AttributeRepositoryError.duplicateFieldUpdate(fieldKey: update.fieldKey)
                }
                guard let def = definition(scope: update.scope, fieldKey: update.fieldKey) else {
                    throw AttributeRepositoryError.definitionNotFound(scope: update.scope, fieldKey: update.fieldKey)
                }
                if def.readOnly {
                    throw AttributeRepositoryError.readOnly(fieldKey: def.fieldKey, label: def.label)
                }
                let normalized: AttributeValue?
                if let rawValue = update.value {
                    normalized = try AttributeValueValidator.validate(rawValue, definition: def)
                } else {
                    normalized = nil
                }
                let current = values[patch.itemKey]?[update.scope.canonicalKey]?[update.fieldKey]
                let currentVersion = current?.version ?? 0
                if currentVersion != update.expectedVersion {
                    conflicts.append(AttributeFieldConflict(
                        itemKey: patch.itemKey,
                        scope: update.scope,
                        fieldKey: update.fieldKey,
                        expectedVersion: update.expectedVersion,
                        current: current
                    ))
                }
                prepared.append((def, update, normalized))
            }
            validatedPatches.append((patch.itemKey, prepared))
        }

        if !conflicts.isEmpty {
            return .conflict(conflicts)
        }

        let now = Date()
        var applied: [(itemKey: String, fields: [AttributeFieldState])] = []
        for entry in validatedPatches {
            var appliedFields: [AttributeFieldState] = []
            for (_, update, normalized) in entry.updates {
                let scopeKey = update.scope.canonicalKey
                let nextVersion = update.expectedVersion + 1
                let field = AttributeFieldState(
                    scope: update.scope,
                    fieldKey: update.fieldKey,
                    version: nextVersion,
                    value: normalized,
                    updatedAt: now
                )
                values[entry.itemKey, default: [:]][scopeKey, default: [:]][update.fieldKey] = field
                appliedFields.append(field)
            }
            applied.append((entry.itemKey, appliedFields))
        }
        return .applied(applied)
    }

    func simulateExternalUpdate(
        itemKey: String,
        scope: AttributeScope,
        fieldKey: String,
        value: AttributeValue?
    ) throws {
        guard let def = definition(scope: scope, fieldKey: fieldKey) else {
            throw AttributeRepositoryError.definitionNotFound(scope: scope, fieldKey: fieldKey)
        }
        if def.readOnly {
            throw AttributeRepositoryError.readOnly(fieldKey: def.fieldKey, label: def.label)
        }
        let normalized = try value.map { try AttributeValueValidator.validate($0, definition: def) }
        let scopeKey = scope.canonicalKey
        let currentVersion = values[itemKey]?[scopeKey]?[fieldKey]?.version ?? 0
        values[itemKey, default: [:]][scopeKey, default: [:]][fieldKey] = AttributeFieldState(
            scope: scope,
            fieldKey: fieldKey,
            version: currentVersion + 1,
            value: normalized,
            updatedAt: Date()
        )
    }

    func seed(itemKey: String, scope: AttributeScope = .global, fieldKey: String, value: AttributeValue?) {
        let scopeKey = scope.canonicalKey
        let nextVersion = (values[itemKey]?[scopeKey]?[fieldKey]?.version ?? 0) + 1
        values[itemKey, default: [:]][scopeKey, default: [:]][fieldKey] = AttributeFieldState(
            scope: scope,
            fieldKey: fieldKey,
            version: nextVersion,
            value: value,
            updatedAt: Date()
        )
    }

    private static func definitionKey(scope: AttributeScope, fieldKey: String) -> String {
        "\(scope.canonicalKey)\0\(fieldKey)"
    }

    // MARK: - Sample Fixture (covers all 12 attribute types + read-only + mixed values)

    static func sampleFixture(instanceID: String = "local") -> InMemoryAttributeRepository {
        let repo = InMemoryAttributeRepository(instanceID: instanceID)

        let statusAttrID = "a0000000000000000000000000000001"
        let optDraft = AttributeOptionRecord(
            id: "b0000000000000000000000000000001", attributeID: statusAttrID,
            label: "草稿", colorHex: "#8A8F98", manualOrder: 0
        )
        let optReview = AttributeOptionRecord(
            id: "b0000000000000000000000000000002", attributeID: statusAttrID,
            label: "审阅中", colorHex: "#F28B30", manualOrder: 1
        )
        let optFinal = AttributeOptionRecord(
            id: "b0000000000000000000000000000003", attributeID: statusAttrID,
            label: "定稿", colorHex: "#3DA86E", manualOrder: 2
        )

        let categoryAttrID = "a0000000000000000000000000000002"
        let optUI = AttributeOptionRecord(
            id: "c0000000000000000000000000000001", attributeID: categoryAttrID,
            label: "UI", colorHex: "#3A86E8", manualOrder: 0
        )
        let optPhoto = AttributeOptionRecord(
            id: "c0000000000000000000000000000002", attributeID: categoryAttrID,
            label: "摄影", colorHex: "#8C63E6", manualOrder: 1
        )
        let optDocs = AttributeOptionRecord(
            id: "c0000000000000000000000000000003", attributeID: categoryAttrID,
            label: "文档", colorHex: "#3DA86E", manualOrder: 2
        )

        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000010", instanceID: instanceID,
            fieldKey: "rating", label: "评分", valueType: .rating,
            description: "1-5 星，可清空"
        ))
        repo.define(AttributeDefinitionRecord(
            id: statusAttrID, instanceID: instanceID,
            fieldKey: "status", label: "状态", valueType: .singleSelect,
            options: [optDraft, optReview, optFinal]
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000011", instanceID: instanceID,
            fieldKey: "notes", label: "备注", valueType: .text,
            description: "文件备注说明", isMultiline: true
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000012", instanceID: instanceID,
            fieldKey: "source_format", label: "源格式", valueType: .text,
            description: "由存储源提供，只读", readOnly: true
        ))
        repo.define(AttributeDefinitionRecord(
            id: categoryAttrID, instanceID: instanceID,
            fieldKey: "categories", label: "分类", valueType: .multiSelect,
            options: [optUI, optPhoto, optDocs]
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000013", instanceID: instanceID,
            fieldKey: "progress", label: "进度", valueType: .progress
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000014", instanceID: instanceID,
            fieldKey: "approved", label: "已审核", valueType: .boolean
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000015", instanceID: instanceID,
            fieldKey: "score", label: "权重", valueType: .number
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000016", instanceID: instanceID,
            fieldKey: "due_date", label: "截止日期", valueType: .date
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000017", instanceID: instanceID,
            fieldKey: "captured_at", label: "拍摄时间", valueType: .dateTime
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000018", instanceID: instanceID,
            fieldKey: "schedule", label: "周期", valueType: .range
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000019", instanceID: instanceID,
            fieldKey: "source_url", label: "来源链接", valueType: .url
        ))
        repo.define(AttributeDefinitionRecord(
            id: "a0000000000000000000000000000020", instanceID: instanceID,
            fieldKey: "accent_color", label: "标记色", valueType: .color
        ))

        // Seed sample items so `notes` + `photo-2` exhibit mixed values cleanly.
        repo.seed(itemKey: "notes", fieldKey: "rating", value: .rating(4))
        repo.seed(itemKey: "notes", fieldKey: "status", value: .singleSelect(optReview.id))
        repo.seed(itemKey: "notes", fieldKey: "notes", value: .text("设计说明草稿"))
        repo.seed(itemKey: "notes", fieldKey: "source_format", value: .text("Markdown (UTF-8)"))
        repo.seed(itemKey: "notes", fieldKey: "categories", value: .multiSelect([optUI.id, optDocs.id]))
        repo.seed(itemKey: "notes", fieldKey: "progress", value: .progress(60))
        repo.seed(itemKey: "notes", fieldKey: "approved", value: .boolean(false))
        repo.seed(itemKey: "notes", fieldKey: "score", value: .number(10))
        repo.seed(itemKey: "notes", fieldKey: "due_date", value: .date("2026-12-30"))
        repo.seed(itemKey: "notes", fieldKey: "schedule", value: .range(start: "2026-12-01", end: "2026-12-30"))
        repo.seed(itemKey: "notes", fieldKey: "source_url", value: .url("https://folio.local/docs/notes"))
        repo.seed(itemKey: "notes", fieldKey: "accent_color", value: .color("#3A86E8"))

        repo.seed(itemKey: "photo-2", fieldKey: "rating", value: .rating(2))
        repo.seed(itemKey: "photo-2", fieldKey: "status", value: .singleSelect(optFinal.id))
        repo.seed(itemKey: "photo-2", fieldKey: "notes", value: .text("外拍原片"))
        repo.seed(itemKey: "photo-2", fieldKey: "source_format", value: .text("JPEG (sRGB)"))
        repo.seed(itemKey: "photo-2", fieldKey: "categories", value: .multiSelect([optUI.id, optPhoto.id]))
        repo.seed(itemKey: "photo-2", fieldKey: "progress", value: .progress(90))
        repo.seed(itemKey: "photo-2", fieldKey: "approved", value: .boolean(true))
        repo.seed(itemKey: "photo-2", fieldKey: "score", value: .number(25))
        repo.seed(itemKey: "photo-2", fieldKey: "due_date", value: .date("2026-12-30"))
        repo.seed(itemKey: "photo-2", fieldKey: "accent_color", value: .color("#8C63E6"))

        repo.seed(itemKey: "report", fieldKey: "rating", value: .rating(5))
        repo.seed(itemKey: "report", fieldKey: "status", value: .singleSelect(optFinal.id))
        repo.seed(itemKey: "report", fieldKey: "notes", value: .text("Q4 交付报告"))
        repo.seed(itemKey: "report", fieldKey: "source_format", value: .text("PDF 1.7"))
        repo.seed(itemKey: "report", fieldKey: "progress", value: .progress(100))
        repo.seed(itemKey: "report", fieldKey: "approved", value: .boolean(true))

        return repo
    }
}
