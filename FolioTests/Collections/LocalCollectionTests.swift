import Foundation
import Testing
@testable import Folio

@MainActor
struct LocalCollectionTests {
    @Test func unifiedMembershipUsesRealReferencesAndVirtualBrowserScope() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "c\(UUID().uuidString.prefix(8))")
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let manualFile = initial.appending(path: "manual.txt")
        let dynamicFile = initial.appending(path: "photo.txt")
        let originalBytes = Data("reference me".utf8)
        try originalBytes.write(to: manualFile)
        try originalBytes.write(to: dynamicFile)
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let source = LocalDirectorySource(context: context)
        let service = source.collections
        let browser = BrowserState(client: source)
        await browser.loadPending()
        let directory = try #require(browser.directory)
        let manual = try #require(directory.items.first { $0.name == "manual.txt" }?.resource)
        let dynamic = try #require(directory.items.first { $0.name == "photo.txt" }?.resource)
        let manualRef = try SavedResource(manual)
        let dynamicRef = try SavedResource(dynamic)
        let workspace = UUID()
        let rootID = try await service.create(name: "Project")
        let childID = try await service.create(name: "Album", parentID: rootID, workspaceID: workspace)
        #expect(try await service.list(workspaceID: workspace).map(\.id) == [rootID, childID])
        #expect(try await service.list(workspaceID: UUID()).map(\.id) == [rootID])
        var illegalParent = CollectionEdit.Parent()
        illegalParent.id = childID
        await #expect(throws: DirectoryFailure.self) { try await service.edit(.move(illegalParent), collectionID: rootID) }
        let navigator = CollectionNavigator()
        await navigator.refresh(in: browser, workspaceID: workspace)
        let result = CommandResult.search(": Album", in: CommandContext(browser: browser, collections: navigator))
        #expect(result.map(\.title) == ["Project / Album"])

        var foreign = dynamic
        foreign.id.source.instanceID = String(repeating: "b", count: 32)
        await #expect(throws: DirectoryFailure.self) {
            try await service.add([manualRef, SavedResource(foreign)], to: rootID)
        }
        #expect(try await service.get(rootID).members.isEmpty)

        try await service.add([manualRef], to: rootID)
        try await service.add([dynamicRef, manualRef], to: childID)
        let rule = #"{"version":1,"predicate":{"op":"name","mode":"contains","value":"photo"}}"#
        try await service.setRule(rule, for: rootID)
        let hybrid = try await service.get(rootID)
        #expect(hybrid.collection.id == rootID)
        #expect(hybrid.members.map(\.name) == ["manual.txt", "photo.txt"])
        #expect(hybrid.members.map(\.origin) == [.manual, .dynamic])

        #expect(browser.openCollection(id: rootID))
        await browser.loadPending()
        #expect(browser.inspectorProjectScope == .collectionMember(collectionID: rootID))
        #expect(browser.currentLocation?.collectionID == rootID)
        #expect(browser.directory?.items.map(\.name) == ["manual.txt", "photo.txt"])
        let selected = try #require(browser.directory?.items.first)
        browser.select([selected.id])
        #expect(!DeleteConfirmation.isAvailable(in: browser))
        let manualID = hybrid.members[0].folioID
        let dynamicID = hybrid.members[1].folioID

        #expect(browser.openCollection(id: childID))
        await browser.loadPending()
        #expect(browser.inspectorProjectScope == .collectionMember(collectionID: childID))
        #expect(browser.currentLocation?.id != BrowserLocation.collection(rootID, source: manual.id.source).id)
        let pinnedFile = try #require(browser.directory?.items.first { $0.name == "manual.txt" })
        try await service.changeMember(manualID, in: childID, to: .pin)
        browser.retryLoad()
        await browser.loadPending()
        #expect(browser.sortedItems.map(\.name) == ["photo.txt", "manual.txt"])
        #expect(browser.isPinned(pinnedFile.id))
        #expect(browser.goBack())
        await browser.loadPending()
        #expect(browser.inspectorProjectScope == .collectionMember(collectionID: rootID))
        #expect(!browser.isPinned(pinnedFile.id))
        let encoded = try JSONEncoder().encode(#require(browser.currentLocation))
        #expect(try JSONDecoder().decode(BrowserLocation.self, from: encoded) == browser.currentLocation)

        try await service.changeMember(manualID, in: rootID, to: .remove)
        try await service.changeMember(dynamicID, in: rootID, to: .remove)
        let excluded = try await service.get(rootID)
        #expect(excluded.members.isEmpty)
        #expect(excluded.exclusions.map(\.folioID) == [dynamicID])
        try await service.changeMember(dynamicID, in: rootID, to: .restore)
        #expect(try await service.get(rootID).members.map(\.folioID) == [dynamicID])
        try await service.changeMember(dynamicID, in: rootID, to: .remove)
        try await service.add([dynamicRef], to: rootID)
        let readded = try await service.get(rootID)
        #expect(readded.exclusions.isEmpty)
        #expect(readded.members.map(\.origin) == [.both])

        await #expect(throws: DirectoryFailure.self) { try await service.edit(.delete(true), collectionID: rootID) }
        try await service.edit(.delete(true), collectionID: childID)
        try await service.edit(.delete(true), collectionID: rootID)
        #expect(try await service.list(workspaceID: workspace).isEmpty)
        #expect(try Data(contentsOf: manualFile) == originalBytes)
        #expect(try Data(contentsOf: dynamicFile) == originalBytes)
        await navigator.refreshAfterEdit(in: browser, workspaceID: workspace, edited: rootID, deleted: true)
        await browser.loadPending()
        #expect(browser.currentLocation == directory.location)
        #expect(browser.inspectorProjectScope == nil)
    }
}
