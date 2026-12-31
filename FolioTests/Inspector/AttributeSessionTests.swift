import Foundation
import Testing
@testable import Folio

@MainActor
struct AttributeSessionTests {
    @Test func allTwelveAttributeTypesRoundTripAndRatingClearsToNil() async throws {
        let repo = InMemoryAttributeRepository.sampleFixture()
        let session = AttributeSession(repository: repo)
        let items = ["notes"]

        // Verify all 12 value types are defined dynamically in the fixture.
        let types = Set(session.definitions().map(\.valueType))
        #expect(types == Set(AttributeValueType.allCases).subtracting([.relation, .formula]))

        // Rating updates and explicitly clears to nil (never 0).
        #expect(await session.applyField("rating", value: .rating(5), to: items))
        #expect(session.selectionValue(for: "rating", itemKeys: items) == .single(.rating(5)))
        #expect(await session.applyField("rating", value: nil, to: items))
        #expect(session.selectionValue(for: "rating", itemKeys: items) == .empty)
        let ratingState = try #require(repo.readValues(itemKeys: items, scope: .global)["notes"]?["rating"])
        #expect(ratingState.value == nil)
        #expect(ratingState.version == 3)

        // Date, datetime, range, url, color, number, boolean, progress round-trip.
        let sampleDate = Date(timeIntervalSince1970: 1_767_139_200)
        #expect(await session.applyField("notes", value: .text("更新备注"), to: items))
        #expect(await session.applyField("score", value: .number(42.5), to: items))
        #expect(await session.applyField("approved", value: .boolean(true), to: items))
        #expect(await session.applyField("due_date", value: .date("2027-01-15"), to: items))
        #expect(await session.applyField("captured_at", value: .dateTime(sampleDate), to: items))
        #expect(await session.applyField("schedule", value: .range(start: "2027-01-01", end: "2027-01-15"), to: items))
        #expect(await session.applyField("source_url", value: .url("https://example.com/folio"), to: items))
        #expect(await session.applyField("accent_color", value: .color("#abc"), to: items))
        #expect(await session.applyField("progress", value: .progress(75), to: items))

        #expect(session.selectionValue(for: "notes", itemKeys: items) == .single(.text("更新备注")))
        #expect(session.selectionValue(for: "score", itemKeys: items) == .single(.number(42.5)))
        #expect(session.selectionValue(for: "approved", itemKeys: items) == .single(.boolean(true)))
        #expect(session.selectionValue(for: "due_date", itemKeys: items) == .single(.date("2027-01-15")))
        #expect(session.selectionValue(for: "captured_at", itemKeys: items) == .single(.dateTime(sampleDate)))
        #expect(session.selectionValue(for: "schedule", itemKeys: items) == .single(.range(start: "2027-01-01", end: "2027-01-15")))
        #expect(session.selectionValue(for: "source_url", itemKeys: items) == .single(.url("https://example.com/folio")))
        #expect(session.selectionValue(for: "accent_color", itemKeys: items) == .single(.color("#AABBCC")))
        #expect(session.selectionValue(for: "progress", itemKeys: items) == .single(.progress(75)))

        // Invalid rating (0), inverted range, malformed URL rejected cleanly without overwriting.
        #expect(await !session.applyField("rating", value: .rating(0), to: items))
        #expect(await !session.applyField("schedule", value: .range(start: "2027-02-01", end: "2027-01-01"), to: items))
        #expect(await !session.applyField("source_url", value: .url("not-a-url"), to: items))
        #expect(session.selectionValue(for: "source_url", itemKeys: items) == .single(.url("https://example.com/folio")))
    }

    @Test func multiSelectionShowsMixedValuesAndOnlyPatchesTheEditedField() async throws {
        let repo = InMemoryAttributeRepository.sampleFixture()
        let session = AttributeSession(repository: repo)
        let pair = ["notes", "photo-2"]

        // Mixed initial values on notes + photo-2.
        #expect(session.selectionValue(for: "rating", itemKeys: pair) == .mixed)
        #expect(session.selectionValue(for: "status", itemKeys: pair) == .mixed)
        #expect(session.selectionValue(for: "notes", itemKeys: pair) == .mixed)
        #expect(session.selectionValue(for: "progress", itemKeys: pair) == .mixed)
        #expect(session.selectionValue(for: "approved", itemKeys: pair) == .mixed)
        #expect(session.selectionValue(for: "due_date", itemKeys: pair) == .single(.date("2026-12-30")))

        let before = repo.readValues(itemKeys: pair, scope: .global)
        let notesVersionBefore = try #require(before["notes"]?["notes"]?.version)
        let photoNotesVersionBefore = try #require(before["photo-2"]?["notes"]?.version)
        let progressVersionBefore = try #require(before["notes"]?["progress"]?.version)

        // Edit ONLY `rating` -> all other fields stay untouched with identical versions.
        #expect(await session.applyField("rating", value: .rating(5), to: pair))
        #expect(session.selectionValue(for: "rating", itemKeys: pair) == .single(.rating(5)))
        #expect(session.selectionValue(for: "notes", itemKeys: pair) == .mixed)
        #expect(session.selectionValue(for: "status", itemKeys: pair) == .mixed)
        #expect(session.selectionValue(for: "progress", itemKeys: pair) == .mixed)

        let after = repo.readValues(itemKeys: pair, scope: .global)
        #expect(after["notes"]?["notes"]?.version == notesVersionBefore)
        #expect(after["photo-2"]?["notes"]?.version == photoNotesVersionBefore)
        #expect(after["notes"]?["progress"]?.version == progressVersionBefore)
        #expect(after["notes"]?["notes"]?.value == .text("设计说明草稿"))
        #expect(after["photo-2"]?["notes"]?.value == .text("外拍原片"))

        // Multi-select tristate option toggle only adds `摄影` to missing item without clearing `文档`.
        let photoOpt = "c0000000000000000000000000000002"
        let docsOpt = "c0000000000000000000000000000003"
        let initialSelection = session.multiSelection(fieldKey: "categories", itemKeys: pair)
        #expect(initialSelection.state(of: photoOpt) == .mixed)
        #expect(initialSelection.state(of: docsOpt) == .mixed)
        #expect(await session.toggleMultiSelectOption(fieldKey: "categories", optionID: photoOpt, for: pair))
        #expect(initialSelection.state(of: photoOpt) == .mixed)
        let refreshedSelection = session.multiSelection(fieldKey: "categories", itemKeys: pair)
        #expect(refreshedSelection.state(of: photoOpt) == .all)
        #expect(refreshedSelection.state(of: docsOpt) == .mixed)

        // Switching to a fresh session reading the same repository returns persisted values.
        let reloaded = AttributeSession(repository: repo)
        #expect(reloaded.selectionValue(for: "rating", itemKeys: pair) == .single(.rating(5)))
        #expect(reloaded.selectionValue(for: "notes", itemKeys: ["notes"]) == .single(.text("设计说明草稿")))
    }

    @Test func readOnlyFieldRejectsEditsAndClearsInBothSessionAndRepository() async {
        let repo = InMemoryAttributeRepository.sampleFixture()
        let session = AttributeSession(repository: repo)

        // Session rejects edit & clear on read-only `source_format`.
        #expect(await !session.applyField("source_format", value: .text("篡改格式"), to: ["notes"]))
        #expect(session.errorMessage?.contains("只读") == true)
        #expect(await !session.applyField("source_format", value: nil, to: ["notes"]))
        #expect(session.selectionValue(for: "source_format", itemKeys: ["notes"]) == .single(.text("Markdown (UTF-8)")))

        // Repository also rejects atomic batch containing a read-only field without mutating sibling.
        #expect(throws: AttributeRepositoryError.readOnly(fieldKey: "source_format", label: "源格式")) {
            _ = try repo.patchValuesBatch([
                AttributeBatchItemPatch(
                    itemKey: "notes",
                    updates: [
                        AttributeFieldUpdate(scope: .global, fieldKey: "notes", expectedVersion: 1, value: .text("不应写入")),
                        AttributeFieldUpdate(scope: .global, fieldKey: "source_format", expectedVersion: 1, value: .text("篡改")),
                    ]
                )
            ])
        }
        #expect(session.selectionValue(for: "notes", itemKeys: ["notes"]) == .single(.text("设计说明草稿")))
    }

    @Test func staleWriteDetectsConflictPreservesDraftAndSupportsRetryOrAccept() async throws {
        let repo = InMemoryAttributeRepository.sampleFixture()
        let session = AttributeSession(repository: repo)
        let items = ["notes"]

        // User starts editing `notes`, capturing version 1 snapshot.
        session.beginDraft(fieldKey: "notes", itemKeys: items, text: "我的本地草稿")

        // Concurrent window updates `notes` to version 2.
        session.simulateExternalUpdate(fieldKey: "notes", for: items, value: .text("外部最新备注"))
        #expect(session.selectionValue(for: "notes", itemKeys: items) == .single(.text("外部最新备注")))

        // Submitting user's stale draft MUST fail with conflict and NOT overwrite newer value.
        #expect(await !session.applyField("notes", value: .text("我的本地草稿"), to: items, draftText: "我的本地草稿"))
        #expect(session.selectionValue(for: "notes", itemKeys: items) == .single(.text("外部最新备注")))
        let conflict = try #require(session.conflict(for: "notes", itemKeys: items))
        #expect(conflict.draftText == "我的本地草稿")
        #expect(conflict.latestValues["notes"] == .some(.text("外部最新备注")))
        #expect(session.draftText(fieldKey: "notes", itemKeys: items) == "我的本地草稿")

        // Retry applies preserved draft on top of the latest version (2 -> 3).
        #expect(await session.retryConflict(fieldKey: "notes", itemKeys: items))
        #expect(session.conflict(for: "notes", itemKeys: items) == nil)
        #expect(session.selectionValue(for: "notes", itemKeys: items) == .single(.text("我的本地草稿")))
        #expect(repo.readValues(itemKeys: items, scope: .global)["notes"]?["notes"]?.version == 3)

        // Second conflict: verify `acceptCurrent` discards draft and keeps newer persisted value.
        session.beginDraft(fieldKey: "notes", itemKeys: items, text: "将放弃的草稿")
        session.simulateExternalUpdate(fieldKey: "notes", for: items, value: .text("权威最新值"))
        #expect(await !session.applyField("notes", value: .text("将放弃的草稿"), to: items, draftText: "将放弃的草稿"))
        #expect(session.conflict(for: "notes", itemKeys: items) != nil)
        session.acceptCurrent(fieldKey: "notes", itemKeys: items)
        #expect(session.conflict(for: "notes", itemKeys: items) == nil)
        #expect(session.draftText(fieldKey: "notes", itemKeys: items) == nil)
        #expect(session.selectionValue(for: "notes", itemKeys: items) == .single(.text("权威最新值")))
    }

    @Test func projectContextKeepsStatusOnTheMembershipAndRatingOnTheFile() async throws {
        let a = "11111111111111111111111111111111"
        let b = "22222222222222222222222222222222"
        let repository = InMemoryAttributeRepository.sampleFixture()
        let session = AttributeSession(repository: repository)
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.root)
        let otherBrowser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.root)
        browser.select(["photo-2"])
        otherBrowser.select(["photo-2"])
        browser.showProjectAttributes(for: a)
        otherBrowser.showProjectAttributes(for: b)
        let scopeA = try #require(SelectionInspector(browser: browser, attributes: session).projectScope)
        let scopeB = try #require(SelectionInspector(browser: otherBrowser, attributes: session).projectScope)
        let itemKeys = AttributeSession.itemKeys(for: browser.selectedItems)
        #expect(itemKeys == ["photo-2"])

        for (scope, id, finalLabel) in [(scopeA, a, "定稿"), (scopeB, b, "待审")] {
            repository.define(AttributeDefinitionRecord(
                id: id, scope: scope, fieldKey: "status", label: "项目状态", valueType: .singleSelect,
                options: [AttributeOptionRecord(id: id, attributeID: id, label: finalLabel, manualOrder: 0)]
            ))
        }
        let originalGlobalStatus = session.selectionValue(for: "status", itemKeys: itemKeys)
        #expect(await session.applyField("status", value: .singleSelect(a), to: itemKeys, scope: scopeA))
        #expect(await session.applyField("status", value: .singleSelect(b), to: itemKeys, scope: scopeB))
        #expect(await session.applyField("rating", value: .rating(5), to: itemKeys))

        #expect(session.selectionValue(for: "status", itemKeys: itemKeys, scope: scopeA) == .single(.singleSelect(a)))
        #expect(session.selectionValue(for: "status", itemKeys: itemKeys, scope: scopeB) == .single(.singleSelect(b)))
        #expect(session.selectionValue(for: "rating", itemKeys: AttributeSession.itemKeys(for: otherBrowser.selectedItems)) == .single(.rating(5)))
        browser.navigate(to: SampleDirectorySource.projects)
        browser.goBack()
        #expect(SelectionInspector(browser: browser, attributes: session).projectScope == nil)
        #expect(SelectionInspector(browser: otherBrowser, attributes: session).projectScope == scopeB)
        #expect(session.selectionValue(for: "status", itemKeys: itemKeys) == originalGlobalStatus)
        #expect(session.selectionValue(for: "status", itemKeys: itemKeys, scope: scopeA) == .single(.singleSelect(a)))
    }

}
