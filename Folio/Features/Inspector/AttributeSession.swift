import Foundation
import Observation

/// Coordinates dynamic Inspector attribute definitions, multi-selection mixed values,
/// draft tracking across edits, read-only enforcement, and optimistic-concurrency
/// conflict recovery.
@MainActor @Observable
final class AttributeSession {
    static let samples = AttributeSession(repository: InMemoryAttributeRepository.sampleFixture())

    struct DraftKey: Hashable {
        let selectionSignature: String
        let scopeKey: String
        let fieldKey: String
    }

    let repository: any AttributeRepository
    var errorMessage: String?
    private(set) var conflicts: [DraftKey: AttributeConflictState] = [:]
    private var saving: Set<DraftKey> = []
    let testControlsEnabled: Bool
    private(set) var revision = 0

    /// Captures the version snapshot per `(selectionSignature, scope, fieldKey)` -> `[itemKey: version]`
    /// when a user begins editing, so external writes during editing are detected as stale conflicts.
    private var capturedVersions: [DraftKey: [String: UInt64]] = [:]
    private var textDrafts: [DraftKey: String] = [:]

    init(
        repository: any AttributeRepository,
        testControlsEnabled: Bool = ProcessInfo.processInfo.environment["FOLIO_ATTRIBUTE_TEST_CONTROLS"] == "1"
            || ProcessInfo.processInfo.arguments.contains("--test-attribute-controls")
    ) {
        self.repository = repository
        self.testControlsEnabled = testControlsEnabled
    }

    // MARK: - Item key mapping

    static func itemKey(for item: BrowserItem) -> String {
        if let resource = item.resource, !resource.id.objectID.isEmpty {
            return resource.id.objectID
        }
        return item.id
    }

    static func itemKeys(for items: [BrowserItem]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for item in items {
            let key = itemKey(for: item)
            if seen.insert(key).inserted {
                ordered.append(key)
            }
        }
        return ordered
    }

    static func selectionSignature(for itemKeys: [String]) -> String {
        itemKeys.sorted().joined(separator: "\u{1f}")
    }

    // MARK: - Read APIs

    func definitions(scope: AttributeScope = .global) -> [AttributeDefinitionRecord] {
        _ = revision
        return repository.listDefinitions(scope: scope)
    }

    func fieldStateMap(itemKeys: [String], scope: AttributeScope = .global) -> [String: [String: AttributeFieldState]] {
        _ = revision
        return repository.readValues(itemKeys: itemKeys, scope: scope)
    }

    func selectionValue(
        for fieldKey: String,
        itemKeys: [String],
        scope: AttributeScope = .global
    ) -> AttributeSelectionValue {
        _ = revision
        guard !itemKeys.isEmpty else { return .empty }
        let valuesByItem = repository.readValues(itemKeys: itemKeys, scope: scope)
        let values = itemKeys.map { valuesByItem[$0]?[fieldKey]?.value }
        guard let first = values.first else { return .empty }
        let allEqual = values.dropFirst().allSatisfy { $0 == first }
        if !allEqual { return .mixed }
        guard let concrete = first else { return .empty }
        return .single(concrete)
    }

    func multiSelectOptionState(
        fieldKey: String,
        optionID: String,
        itemKeys: [String],
        scope: AttributeScope = .global
    ) -> AttributeOptionSelectionState {
        _ = revision
        guard !itemKeys.isEmpty else { return .none }
        let valuesByItem = repository.readValues(itemKeys: itemKeys, scope: scope)
        var selectedCount = 0
        for itemKey in itemKeys {
            if case let .multiSelect(ids)? = valuesByItem[itemKey]?[fieldKey]?.value, ids.contains(optionID) {
                selectedCount += 1
            }
        }
        if selectedCount == 0 { return .none }
        if selectedCount == itemKeys.count { return .all }
        return .mixed
    }

    // MARK: - Draft & snapshot version management

    func beginDraft(fieldKey: String, itemKeys: [String], scope: AttributeScope = .global, text: String) {
        let key = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        if capturedVersions[key] == nil {
            let current = repository.readValues(itemKeys: itemKeys, scope: scope)
            var snapshot: [String: UInt64] = [:]
            for itemKey in itemKeys {
                snapshot[itemKey] = current[itemKey]?[fieldKey]?.version ?? 0
            }
            capturedVersions[key] = snapshot
        }
        textDrafts[key] = text
    }

    func draftText(fieldKey: String, itemKeys: [String], scope: AttributeScope = .global) -> String? {
        _ = revision
        let key = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        return textDrafts[key]
    }

    func clearDraft(fieldKey: String, itemKeys: [String], scope: AttributeScope = .global) {
        let key = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        textDrafts.removeValue(forKey: key)
        capturedVersions.removeValue(forKey: key)
    }

    func conflict(for fieldKey: String, itemKeys: [String], scope: AttributeScope = .global) -> AttributeConflictState? {
        conflicts[Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)]
    }

    func isSaving(_ fieldKey: String, itemKeys: [String], scope: AttributeScope) -> Bool {
        saving.contains(Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope))
    }

    func refreshSnapshot() {
        revision += 1
    }

    // MARK: - Field-level writes

    @discardableResult
    func applyField(
        _ fieldKey: String,
        value: AttributeValue?,
        to itemKeys: [String],
        scope: AttributeScope = .global,
        draftText: String? = nil,
        explicitExpectedVersions: [String: UInt64]? = nil
    ) async -> Bool {
        guard !itemKeys.isEmpty else { return false }
        guard let definition = repository.definition(scope: scope, fieldKey: fieldKey) else {
            errorMessage = AttributeRepositoryError.definitionNotFound(scope: scope, fieldKey: fieldKey).localizedDescription
            revision += 1
            return false
        }
        if definition.readOnly {
            errorMessage = AttributeRepositoryError.readOnly(fieldKey: fieldKey, label: definition.label).localizedDescription
            revision += 1
            return false
        }

        let key = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        let currentByItem = repository.readValues(itemKeys: itemKeys, scope: scope)
        let baseVersions = explicitExpectedVersions ?? capturedVersions[key]

        // Only submit this single fieldKey across selected items; all other fields stay untouched.
        let patches: [AttributeBatchItemPatch] = itemKeys.map { itemKey in
            let expected = baseVersions?[itemKey] ?? currentByItem[itemKey]?[fieldKey]?.version ?? 0
            return AttributeBatchItemPatch(
                itemKey: itemKey,
                updates: [
                    AttributeFieldUpdate(
                        scope: scope,
                        fieldKey: fieldKey,
                        expectedVersion: expected,
                        value: value
                    )
                ]
            )
        }

        return await submit(
            patches: patches,
            definition: definition,
            itemKeys: itemKeys,
            draftValue: value,
            draftText: draftText ?? textDrafts[key],
            draftKey: key
        )
    }

    @discardableResult
    func toggleMultiSelectOption(
        fieldKey: String,
        optionID: String,
        for itemKeys: [String],
        scope: AttributeScope = .global
    ) async -> Bool {
        guard !itemKeys.isEmpty else { return false }
        guard let definition = repository.definition(scope: scope, fieldKey: fieldKey) else {
            errorMessage = AttributeRepositoryError.definitionNotFound(scope: scope, fieldKey: fieldKey).localizedDescription
            revision += 1
            return false
        }
        if definition.readOnly {
            errorMessage = AttributeRepositoryError.readOnly(fieldKey: fieldKey, label: definition.label).localizedDescription
            revision += 1
            return false
        }

        let state = multiSelectOptionState(fieldKey: fieldKey, optionID: optionID, itemKeys: itemKeys, scope: scope)
        let shouldAdd = (state != .all)
        let currentByItem = repository.readValues(itemKeys: itemKeys, scope: scope)

        let patches: [AttributeBatchItemPatch] = itemKeys.map { itemKey in
            let existingField = currentByItem[itemKey]?[fieldKey]
            let expected = existingField?.version ?? 0
            var ids: [String]
            if case let .multiSelect(currentIDs)? = existingField?.value {
                ids = currentIDs
            } else {
                ids = []
            }
            if shouldAdd {
                if !ids.contains(optionID) { ids.append(optionID) }
            } else {
                ids.removeAll { $0 == optionID }
            }
            let updatedValue: AttributeValue? = ids.isEmpty ? nil : .multiSelect(ids)
            return AttributeBatchItemPatch(
                itemKey: itemKey,
                updates: [
                    AttributeFieldUpdate(
                        scope: scope,
                        fieldKey: fieldKey,
                        expectedVersion: expected,
                        value: updatedValue
                    )
                ]
            )
        }

        let key = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        return await submit(
            patches: patches,
            definition: definition,
            itemKeys: itemKeys,
            draftValue: nil,
            draftText: nil,
            draftKey: key
        )
    }

    // MARK: - Conflict resolution

    /// Re-applies the user's preserved draft on top of the latest persisted versions.
    @discardableResult
    func retryConflict(fieldKey: String, itemKeys: [String], scope: AttributeScope = .global) async -> Bool {
        let key = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        guard let conflict = conflicts[key],
              let definition = repository.definition(scope: scope, fieldKey: fieldKey) else { return false }
        let patches = conflict.patches.map { patch in
            AttributeBatchItemPatch(itemKey: patch.itemKey, updates: patch.updates.map { update in
                AttributeFieldUpdate(
                    scope: update.scope, fieldKey: update.fieldKey,
                    expectedVersion: conflict.latestVersions[patch.itemKey] ?? update.expectedVersion,
                    value: update.value
                )
            })
        }
        return await submit(patches: patches, definition: definition, itemKeys: itemKeys,
                            draftValue: conflict.draftValue, draftText: conflict.draftText, draftKey: key)
    }

    /// Discards the conflicting draft and refreshes the Inspector to the latest persisted value.
    func acceptCurrent(fieldKey: String, itemKeys: [String], scope: AttributeScope = .global) {
        let key = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        guard conflicts.removeValue(forKey: key) != nil else { return }
        clearDraft(fieldKey: fieldKey, itemKeys: itemKeys, scope: scope)
        errorMessage = nil
        revision += 1
    }

    /// Simulates a concurrent external update behind any captured edit snapshot.
    func simulateExternalUpdate(
        fieldKey: String,
        for itemKeys: [String],
        value: AttributeValue?,
        scope: AttributeScope = .global
    ) {
        guard let firstKey = itemKeys.first else { return }
        // Capture current versions first if no draft snapshot exists yet so subsequent save detects conflict.
        let draftKey = Self.draftKey(fieldKey, itemKeys: itemKeys, scope: scope)
        if capturedVersions[draftKey] == nil {
            let current = repository.readValues(itemKeys: itemKeys, scope: scope)
            var snapshot: [String: UInt64] = [:]
            for itemKey in itemKeys {
                snapshot[itemKey] = current[itemKey]?[fieldKey]?.version ?? 0
            }
            capturedVersions[draftKey] = snapshot
        }
        do {
            try repository.simulateExternalUpdate(
                itemKey: firstKey,
                scope: scope,
                fieldKey: fieldKey,
                value: value
            )
            revision += 1
        } catch {
            errorMessage = error.localizedDescription
            revision += 1
        }
    }

    // MARK: - Helpers

    private func submit(
        patches: [AttributeBatchItemPatch],
        definition: AttributeDefinitionRecord,
        itemKeys: [String],
        draftValue: AttributeValue?,
        draftText: String?,
        draftKey: DraftKey
    ) async -> Bool {
        guard saving.insert(draftKey).inserted else { return false }
        defer { saving.remove(draftKey) }
        do {
            let result = try await repository.patchValuesBatch(patches)
            switch result {
            case .applied:
                conflicts.removeValue(forKey: draftKey)
                textDrafts.removeValue(forKey: draftKey)
                capturedVersions.removeValue(forKey: draftKey)
                errorMessage = nil
                revision += 1
                return true
            case let .conflict(fieldConflicts):
                let fresh = repository.readValues(itemKeys: itemKeys, scope: definition.scope)
                var latestVersions: [String: UInt64] = [:]
                var latestValues: [String: AttributeValue?] = [:]
                for itemKey in itemKeys {
                    let field = fresh[itemKey]?[definition.fieldKey]
                    latestVersions[itemKey] = field?.version ?? 0
                    latestValues[itemKey] = field?.value
                }
                for conflict in fieldConflicts {
                    latestVersions[conflict.itemKey] = conflict.current?.version ?? 0
                    latestValues[conflict.itemKey] = conflict.current?.value
                }
                let message = "「\(definition.label)」已被其他操作更新，未覆盖新值，已保留你的草稿"
                conflicts[draftKey] = AttributeConflictState(
                    patches: patches,
                    draftValue: draftValue,
                    draftText: draftText,
                    latestVersions: latestVersions,
                    latestValues: latestValues,
                    message: message
                )
                if let draftText {
                    textDrafts[draftKey] = draftText
                }
                errorMessage = message
                revision += 1
                return false
            }
        } catch {
            if let draftText {
                textDrafts[draftKey] = draftText
            }
            errorMessage = error.localizedDescription
            revision += 1
            return false
        }
    }

    private static func draftKey(_ fieldKey: String, itemKeys: [String], scope: AttributeScope) -> DraftKey {
        DraftKey(selectionSignature: selectionSignature(for: itemKeys), scopeKey: scope.canonicalKey, fieldKey: fieldKey)
    }
}
