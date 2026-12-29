import Foundation
import Testing
@testable import Folio

@MainActor
struct PointerMappingsTests {
    @Test func profilesRoundTripAndInputReset() throws {
        let store = SettingsStore(url: nil)
        let original = store.active
        #expect(original[.pointerGestures] == .flag(false))
        let scope = PointerMappings.Scope(panel: .active, object: .file)
        var mappings = original.pointerMappings
        #expect(mappings.action(for: .sideBack, in: scope).command == .back)
        #expect(mappings.action(for: .sideForward, in: scope).command == .forward)
        mappings[scope, .sideBack] = .disabled
        mappings[scope, .upRight] = .reverseSort
        try store.update([.pointerGestures: .flag(true), .pointerMappings: .pointerMappings(mappings)])
        let edited = store.active
        let filter = SettingsFilter(query: "侧键", modifiedOnly: true)
        #expect(filter.sections(in: edited).flatMap(\.keys) == [.pointerMappings])
        try store.createProfile(name: "新方案")
        #expect(store.active.pointerMappings == original.pointerMappings)
        #expect(store.active[.pointerGestures] == .flag(false))
        try store.selectProfile(original.id)
        let loaded = try SettingsDocument(json: store.document.json())
        #expect(loaded.active == edited)
        #expect(loaded.active.pointerMappings.action(for: .upRight, in: scope).command == .reverseSort)
        #expect(loaded.active.pointerMappings.action(for: .sideBack, in: scope).command == nil)
        try store.reset(.input)
        #expect(store.active == original)
    }

    @Test func resolveMostSpecificConditionBeforeInheritedRules() {
        var mappings = PointerMappings()
        let file = PointerMappings.Scope(panel: .active, object: .file)
        let folder = PointerMappings.Scope(panel: .active, object: .directory)
        let other = PointerMappings.Scope(panel: .inactive, object: .file)
        let blank = PointerMappings.Scope(panel: .inactive, object: .background)
        mappings[.init(), .right] = .parent
        mappings[.init(object: .file), .right] = .selectAll
        mappings[.init(panel: .active), .right] = .reverseSort
        mappings[file, .right] = .hiddenItems
        #expect(mappings.action(for: .right, in: file).command == .toggleHiddenItems)
        #expect(mappings.action(for: .right, in: folder).command == .reverseSort)
        #expect(mappings.action(for: .right, in: other).command == .selectAll)
        #expect(mappings.action(for: .right, in: blank).command == .parent)
        mappings[file, .right] = nil
        #expect(mappings.action(for: .right, in: file).command == .reverseSort)
        #expect(PointerMappings.Action.allCases.allSatisfy { $0 == .disabled || $0.command != nil })
    }

    @Test func rejectUnknownActionsConditionsAndDuplicateAssignments() throws {
        let row = ["panel": "active", "object": "directory", "trigger": "D", "action": "parent"]
        #expect(PointerMappings(fields: [row, row]) == nil)
        for (key, value) in ["panel": "*", "object": "unknown", "trigger": "RUU",
                             "action": "shell", "script": "external"] {
            var invalid = row
            invalid[key] = value
            let fields = ["input.pointerMappings": [invalid]]
            #expect(throws: SettingsError.invalid("values.input.pointerMappings")) {
                try SettingsJSON.readValues(fields, path: "values")
            }
        }
    }
}
