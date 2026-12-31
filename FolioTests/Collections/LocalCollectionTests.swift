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

    @Test func groupingKeepsManualAndPinyinOrderAfterTagEnrichment() async throws {
        let names = (0..<64).flatMap { index in ["张", "啊", "木", "白"].map { "\($0)\(index).txt" } }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, _ in
            let service = try #require(browser.localFiles?.collections)
            let id = try await service.create(name: "Grouping")
            #expect(!browser.canSortAndGroupLocally)
            browser.showRows(0..<browser.matchCount)
            await browser.prefetch()
            let files = browser.visibleItems.filter { $0.kind == .file }.reversed()
            let references = try files.map { try SavedResource(#require($0.resource)) }
            try await service.add(references, to: id)
            #expect(browser.openCollection(id: id))
            await browser.loadPending()
            try #require(browser.visibleItems.count == names.count)
            #expect(browser.canSortAndGroupLocally)
            browser.setSingleGroup(.kind)

            // Default collection membership order is independent of the default name sort.
            browser.resetSortSpec()
            let members = browser.visibleItems
            let natural = SortSpec.default.apply(to: members)
            #expect(browser.groupedSnapshot(forVisibleItems: members).orderedItems.map(\.id) == natural.map(\.id))
            browser.setPrimarySort(.manual)
            let manual = browser.visibleItems
            #expect(manual.map(\.id) == files.map(\.id))
            #expect(browser.groupedSnapshot(forVisibleItems: manual).orderedItems.map(\.id) == manual.map(\.id))

            browser.setPrimarySort(.name(mode: .pinyin))
            browser.setSingleGroup(.tag())
            let raw = browser.groupedSnapshot(for: members)
            var enriched = browser.visibleItems
            for index in enriched.indices { enriched[index].tagIDs = ["review"] }
            let snapshot = browser.groupedSnapshot(forVisibleItems: enriched)
            #expect(snapshot.orderedItems.map(\.id) == raw.orderedItems.map(\.id))
            #expect(snapshot.orderedItems.first?.name.hasPrefix("啊") == true)
            #expect(snapshot.orderedItems.last?.name.hasPrefix("张") == true)
            let path = GroupPath(segments: [.tag("review")])
            #expect(snapshot.memberIDs(for: path) == enriched.map(\.id))
        }
    }

    @Test func pinningManualMembersIsAtomicAndKeepsCollectionOrder() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt", "C.txt"]) { browser, _ in
            let files = try #require(browser.localFiles)
            let service = files.collections
            let library = files.context.information
            let context = CommandContext(browser: browser)
            let id = try await service.create(name: "Manual and dynamic")
            let items = browser.visibleItems.filter { $0.kind == .file }
            let references = try items.map { try SavedResource(#require($0.resource)) }
            try await service.add([references[1], references[0]], to: id)
            let all = try await service.create(name: "All")
            try await service.add(references, to: all)
            try await service.setRule(#"{"version":1,"predicate":{"op":"name","mode":"contains","value":".txt"}}"#, for: id)
            #expect(browser.openCollection(id: id))
            await browser.loadPending()
            let members = try await service.get(id).members
            #expect(members.map(\.origin) == [.both, .both, .dynamic])
            let command = BrowserCommand.toggleItemPin
            browser.select(Set(items.map(\.id)))
            #expect(!command.isAvailable(in: context))
            browser.select([items[2].id])
            #expect(!command.isAvailable(in: context))
            browser.select([items[0].id, items[1].id])
            for pinned in [true, false] {
                #expect(command.isAvailable(in: context))
                command.perform(in: context)
                #expect(!command.isAvailable(in: context))
                let limit = ContinuousClock.now + .seconds(3)
                while browser.savingCollectionPins && ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(browser.pinError == nil && !browser.savingCollectionPins)
                #expect(browser.isPinned(items[0].id) == pinned && browser.isPinned(items[1].id) == pinned)
                #expect(try await service.get(id).members.map(\.pinned) == [pinned, pinned, false])
                #expect(browser.sortedItems.map(\.name) == ["B.txt", "A.txt", "C.txt"])
            }
            try await service.changeMember(members[1].folioID, in: id, to: .remove)
            await #expect(throws: InformationError.self) {
                try await library.setPinned(true, members: Array(members.prefix(2)), in: id)
            }
            #expect(await library.pinnedMembers(in: id).isEmpty)
            #expect(BrowserCommand.sortBy(.manual).isAvailable(in: context))
            browser.setPrimarySort(.manual, direction: .desc)
            #expect(browser.goBack())
            await browser.loadPending()
            #expect(browser.sortSpec.isDefault)
            #expect(browser.sortedItems.filter { $0.kind == .file }.map(\.name) == ["A.txt", "B.txt", "C.txt"])
        }
    }
}
