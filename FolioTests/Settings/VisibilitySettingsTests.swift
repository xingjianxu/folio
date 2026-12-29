import Foundation
import Testing
@testable import Folio

@MainActor
struct VisibilitySettingsTests {
    private func folder(_ path: String) -> FolioLocation {
        var location = FolioLocation()
        location.source.instanceID = "fixture"
        location.source.sourceID = "local"
        location.address.local.kind = .directory
        location.address.local.path = Data(path.utf8)
        return location
    }

    @Test func inheritsAndOverridesBySpaceAndPathComponentRegardlessOfInputOrder() throws {
        let store = SettingsStore(url: nil)
        let space = UUID()
        let layers: [VisibilityLayer] = [
            .init(scope: .directory, target: "/work/project", replace: true,
                  rules: [.init(kind: .type, pattern: ".log")]),
            .init(scope: .directory, target: "/work", rules: [.init(kind: .wildcard, pattern: "tmp?")]),
            .init(scope: .space, target: space.uuidString,
                  rules: [.init(kind: .path, pattern: "/work/build"), .init(pattern: "ignored", enabled: false)]),
            .init(rules: [.init(pattern: "lock"), .init(kind: .regex, pattern: "^private")])
        ]
        try store.update([.visibility: .visibility(layers), .respectGitignore: .flag(true)])
        let profile = try SettingsDocument(json: store.document.json()).active
        #expect(profile == store.active)
        let settings = VisibilitySettings(profile: profile, space: space)
        let work = try #require(settings.resolved(at: folder("/work/project2")))
        #expect(work.rules.map(\.kind) == [.name, .regex, .path, .wildcard])
        #expect(work.respectGitignore)
        let subfolder = try #require(settings.resolved(at: folder("/work/project/reports")))
        #expect(subfolder.rules.map(\.kind) == [.type])
        #expect(!subfolder.respectGitignore)
        let other = try #require(VisibilitySettings(profile: profile, space: UUID()).resolved(at: folder("/worker")))
        #expect(other.rules.map(\.pattern) == ["lock", "^private"])
        var override = layers[2]
        override.replace = true
        override.rules = []
        try store.update([.visibility: .visibility([layers[3], override])])
        #expect(VisibilitySettings(profile: store.active, space: space).resolved(at: folder("/work")) == nil)
        try store.createProfile(name: "clean")
        #expect(VisibilitySettings(profile: store.active, space: space).resolved(at: folder("/work")) == nil)
        try store.selectProfile(profile.id)
        try store.reset(.rules)
        #expect(store.active.overrides.isEmpty)
    }

    @Test func invalidEditsNeverReplaceTheActiveRulesOrEnterHistory() throws {
        let store = SettingsStore(url: nil)
        let layer = VisibilityLayer(rules: [.init(kind: .regex, pattern: "^ok")])
        try store.update([.visibility: .visibility([layer])])
        let before = store.document
        for invalid in [
            VisibilityLayer(rules: [.init(kind: .regex, pattern: "[")]),
            .init(rules: [.init(kind: .path, pattern: "relative")]),
            .init(rules: [.init(kind: .type, pattern: "unknown")]),
            .init(rules: [.init(kind: .name, pattern: String(repeating: "a", count: 1025))]),
            .init(scope: .directory, target: "/foo/../bar"),
            .init(scope: .space, target: "missing")
        ] {
            #expect(throws: SettingsError.self) { try store.update([.visibility: .visibility([invalid])]) }
        }
        let json = String(decoding: try before.json(), as: UTF8.self)
        for malformed in [json.replacingOccurrences(of: "^ok", with: "["),
                          json.replacingOccurrences(of: "\"pattern\"", with: "\"secret\":1,\"pattern\"")] {
            #expect(throws: SettingsError.self) { try store.applyJSON(Data(malformed.utf8)) }
        }
        #expect(store.document == before)
        #expect(store.changes.count == 1)
        let archive = try SettingsArchive(json: SettingsArchive.export(store.active, groups: [.rules]))
        #expect(archive.values[.visibility] == .visibility([layer]))
    }

    @Test func requestVisibilityIsBoundToBrowserResultsAndDoesNotAffectOtherClients() async throws {
        let store = SettingsStore(url: nil)
        let folder = folder("/work")
        let client = Client(folder: folder)
        let browser = BrowserState(client: client)
        await browser.loadPending()
        #expect(client.requests.last?.hasVisibility == false)
        let rule = VisibilityRule(pattern: "hidden")
        try store.update([.visibility: .visibility([.init(scope: .directory, target: "/work", rules: [rule])])])
        browser.applyVisibility(VisibilitySettings(profile: store.active, space: nil))
        await browser.loadPending()
        #expect(client.requests.last?.visibility.rules == [rule.message])
        #expect(client.requests.last?.excludeHidden == true)
        browser.toggleHiddenItems()
        await browser.loadPending()
        #expect(client.requests.last?.visibility.rules == [rule.message])
        #expect(client.requests.last?.excludeHidden == false)
        browser.toggleHiddenItems()
        await browser.loadPending()
        #expect(client.requests.last?.excludeHidden == true)
        let raw = DirectoryQuery(location: nil, ascending: true, text: "", locate: false)
        #expect(!raw.request(at: folder, offset: 0, limit: 1).hasVisibility)
        #expect(!raw.excludeHidden)
    }

    @Test func invalidVisibilityRulesKeepLastSnapshotUntilCorrected() async throws {
        let location = folder("/work")
        let client = Client(folder: location)
        let browser = BrowserState(client: client)
        await browser.loadPending()
        let store = SettingsStore(url: nil)
        // Simulate a directory read rejecting a rule that passed settings validation.
        let unsupported = VisibilityRule(kind: .regex, pattern: "(?=draft)")
        try store.update([.visibility: .visibility([.init(rules: [unsupported])])])
        client.rejectRules = true
        browser.applyVisibility(VisibilitySettings(profile: store.active, space: nil))
        await browser.loadPending()
        #expect(browser.currentLocation == BrowserLocation(location))
        #expect(browser.errorMessage == DirectoryFailure(.invalidVisibility).message)
        #expect(browser.filterError == nil)
        client.rejectRules = false
        try store.update([.visibility: .visibility([.init(rules: [.init(kind: .regex, pattern: "^draft")])])])
        browser.applyVisibility(VisibilitySettings(profile: store.active, space: nil))
        await browser.loadPending()
        #expect(client.requests.last?.visibility.rules.first?.pattern == "^draft")
        #expect(browser.errorMessage == nil)
        #expect(browser.currentLocation == BrowserLocation(location))
    }

    private final class Client: DirectoryClient {
        var rejectRules = false
        let folder: FolioLocation
        var requests: [DirectoryPageQuery] = []

        init(folder: FolioLocation) { self.folder = folder }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            requests.append(query.request(at: folder, offset: 0, limit: 1))
            if rejectRules { throw DirectoryFailure(.invalidVisibility) }
            return BrowserDirectory(location: BrowserLocation(folder), name: "work", items: [])
        }
    }
}
