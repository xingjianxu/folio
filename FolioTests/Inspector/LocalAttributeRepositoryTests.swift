import Foundation
import Testing
@testable import Folio

@MainActor
struct LocalAttributeRepositoryTests {
    @Test func repositoryScopesStateAndKeepsVersionsAcrossInspectorSnapshots() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "a\(UUID().uuidString.prefix(8))")
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try Data("image".utf8).write(to: initial.appending(path: "photo.jpg"))
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let source = LocalDirectorySource(context: context)
        let directory = try await source.list(DirectoryQuery(location: nil, ascending: true, text: "", locate: false))
        let resource = try #require(directory.items.first?.resource)
        let keys = [resource.id.objectID]

        let global = try await context.information.listColumnFields(for: resource, project: nil)
        #expect(global.contains { $0.fieldKey == "rating" })
        #expect(await context.information.catalog.files.isEmpty)
        let initRepository = LocalAttributeRepository(context: context)
        _ = try await initRepository.load([resource], projectScope: nil)
        #expect(await context.information.catalog.files.isEmpty)

        let a = String(repeating: "a", count: 32)
        let b = String(repeating: "b", count: 32)
        try await seedProjects(context: context, files: [resource], a: a, b: b)

        let aScope = AttributeScope.collectionMember(collectionID: a)
        let bScope = AttributeScope.collectionMember(collectionID: b)
        let aRepo = LocalAttributeRepository(context: context)
        let bRepo = LocalAttributeRepository(context: context)
        let aSession = AttributeSession(repository: aRepo)
        let bSession = AttributeSession(repository: bRepo)
        _ = try await aRepo.load([resource], projectScope: aScope)
        _ = try await bRepo.load([resource], projectScope: bScope)
        let choices = try await context.information.listColumnFields(for: resource, project: aScope)
        #expect(choices == aSession.listFields(project: aScope))
        #expect(choices.contains { $0.scope == aScope } && !choices.contains { $0.scope == bScope })
        #expect(try await context.information.listColumnFields(for: resource, project: nil) == global)
        let statusA = try #require(aSession.definitions(scope: aScope).first?.options.first)
        let statusB = try #require(bSession.definitions(scope: bScope).first?.options.first)
        #expect(statusA.label == "定稿")
        #expect(statusB.label == "待审")
        #expect(await aSession.applyField("status", value: .singleSelect(statusA.id), to: keys, scope: aScope))
        #expect(await bSession.applyField("status", value: .singleSelect(statusB.id), to: keys, scope: bScope))
        #expect(await aSession.applyField("rating", value: .rating(5), to: keys))
        #expect(await !bSession.applyField("rating", value: .rating(4), to: keys))
        #expect(bSession.conflict(for: "rating", itemKeys: keys)?.latestValues[keys[0]] == .some(.rating(5)))

        _ = try await bRepo.load([resource], projectScope: bScope)
        #expect(bSession.selectionValue(for: "rating", itemKeys: keys) == .single(.rating(5)))
        #expect(bSession.selectionValue(for: "status", itemKeys: keys, scope: bScope) == .single(.singleSelect(statusB.id)))
        #expect(aSession.selectionValue(for: "status", itemKeys: keys, scope: aScope) == .single(.singleSelect(statusA.id)))
        // Clear and reset the same image through the board. Re-read both
        // projects independently, including the unrelated global rating.
        let image = try #require(directory.items.first)
        let boardID = UUID()
        func board() -> MemberBoard {
            MemberBoard(session: aSession, collectionID: a, fieldID: nil, items: [image], boardID: boardID)
        }
        let initialBoard = board()
        let original = try #require(initialBoard.card(for: image))
        #expect(await initialBoard.move(original, to: initialBoard.lanes[0]))
        _ = try await aRepo.load([resource], projectScope: aScope)
        #expect(aSession.selectionValue(for: "status", itemKeys: keys, scope: aScope) == .empty)
        let cleared = board()
        let reset = try #require(cleared.card(for: image))
        #expect(await cleared.move(reset, to: cleared.lanes[1]))
        _ = try await aRepo.load([resource], projectScope: aScope)
        _ = try await bRepo.load([resource], projectScope: bScope)
        #expect(aSession.selectionValue(for: "status", itemKeys: keys, scope: aScope) == .single(.singleSelect(statusA.id)))
        #expect(bSession.selectionValue(for: "status", itemKeys: keys, scope: bScope) == .single(.singleSelect(statusB.id)))
        #expect(bSession.selectionValue(for: "rating", itemKeys: keys) == .single(.rating(5)))
        #expect(bRepo.readValues(itemKeys: keys, scope: bScope)[keys[0]]?["status"]?.version == 1)
        #expect(try Data(contentsOf: initial.appending(path: "photo.jpg")) == Data("image".utf8))
        _ = try await aRepo.load([resource], projectScope: nil)
        #expect(aSession.definitions().map(\.fieldKey) == ["rating", "notes"])
        #expect(aSession.definitions(scope: aScope).isEmpty)
        #expect(await !aSession.applyField("status", value: .singleSelect(statusA.id), to: keys))
    }

    #if os(macOS)
    @Test(arguments: ["", "Dra"])
    func gallerySaveReloadsTheCollectionAndKeepsProjectStatusOnTheNewResource(filter: String) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Draft.txt"]) { browser, folder in
            let localFiles = try #require(browser.localFiles)
            let context = localFiles.context
            let file = folder.appending(path: "Draft.txt")
            try Data("Draft".utf8).write(to: file)
            browser.retryLoad()
            await browser.loadPending()
            let original = try #require(browser.visibleItems.first { $0.name == "Draft.txt" }?.resource)
            let repository = LocalAttributeRepository(context: context)
            _ = try await repository.load([original], projectScope: nil)
            let project = String(repeating: "a", count: 32)
            try await seedProjects(context: context, files: [original], a: project, b: String(repeating: "b", count: 32))
            try #require(browser.openCollection(id: project))
            await browser.loadPending()
            let member = try #require(browser.visibleItems.first)
            let folioID = try #require(browser.directory?.collectionItems[member.id]?.reference.folioID)
            let scope = AttributeScope.collectionMember(collectionID: project)
            _ = try await repository.load([original], projectScope: scope)
            let inspector = AttributeSession(repository: repository)
            let status = try #require(inspector.definitions(scope: scope).first?.options.first)
            #expect(status.label == "定稿")
            try #require(await inspector.applyField("status", value: .singleSelect(status.id),
                                                    to: [original.id.objectID], scope: scope))
            browser.viewKind = .gallery
            browser.select([member.id])
            if !filter.isEmpty {
                browser.updateFilter(filter)
                await browser.loadPending()
            }
            let document = try await TextEditDocument.begin(member, using: localFiles, encoding: .utf8)
            #expect(document.draft == "Draft")
            document.draft = "Final"
            _ = try await document.save(in: browser)
            await browser.loadPending()

            #expect(browser.errorMessage == nil && browser.pendingOutput == nil)
            #expect(browser.collectionID == project && browser.viewKind == .gallery)
            #expect(browser.filterQuery == filter)
            let current = try #require(browser.galleryItem(in: browser.visibleItems))
            let saved = try #require(current.resource)
            #expect(saved.id != original.id && saved.address == original.address)
            #expect(browser.selectedIDs == [current.id])
            #expect(browser.directory?.collectionItems[current.id]?.reference.folioID == folioID)
            let preview = PreviewRequest(reference: try SavedResource(saved), revision: saved, localFiles: localFiles)
            guard case .text(.source, let text) = try await preview.load(item: current, localFiles: localFiles) else {
                Issue.record("Expected the saved collection member in the gallery")
                return
            }
            #expect(text.value == "Final")
            if !filter.isEmpty {
                browser.updateFilter("")
                await browser.loadPending()
                #expect(browser.selectedIDs == [current.id] && browser.focusedID == current.id)
            }
            _ = try await repository.load([saved], projectScope: scope)
            let board = MemberBoard(session: inspector, collectionID: project, fieldID: nil,
                                    items: browser.visibleItems, boardID: UUID())
            #expect(board.lanes.first { $0.label == "定稿" }?.items.map(\.id) == [current.id])
        }
    }
    #endif

    private func seedProjects(context: FolioContext, files: [FolioResource], a: String, b: String) async throws {
        let instance = context.instanceID
        try await context.information.change { @Sendable state in
            let manualIDs = files.map { state.identify($0) }
            for (id, name, option) in [(a, "图鉴", "定稿"), (b, "展览", "待审")] {
                let record = FolioCollectionRecord.with { $0.id = id; $0.name = name }
                let field = Catalog.id()
                state.albums.append(Album(record: record, manual: manualIDs))
                state.definitions.append(AttributeDefinitionRecord(
                    id: field, instanceID: instance, scope: .collectionMember(collectionID: id),
                    fieldKey: "status", label: "项目状态", valueType: .singleSelect,
                    options: [.init(id: Catalog.id(), attributeID: field, label: option, manualOrder: 0)]
                ))
            }
        }
    }
}

extension LocalAttributeRepositoryTests {
    @Test func copyingAndMovingUnregisteredFoldersPreservesKnownChildrenAndScopeBoundaries() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "Original")
        let copy = root.appending(path: "Duplicate")
        let moved = root.appending(path: "Renamed")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = folder.appending(path: "A.txt")
        try Data("content".utf8).write(to: text)
        let context = FolioContext(dataDirectory: root.appending(path: "library"))
        let store = context.information
        let source = context.source
        let original = try LocalFiles.resource(at: text, source: source)
        let parent = try LocalFiles.resource(at: folder, source: source)
        let reference = FolioActionSource.with { $0.id = parent.id; $0.address = parent.address }
        let id = try await store.change { @Sendable state in
            let id = state.identify(original)
            state.tags["test"] = "Test"
            state.files[id]?.tags = ["test"]
            state.files[id]?.fields = [
                .init(scope: .global, fieldKey: "rating", version: 3, value: .rating(5), updatedAt: .now),
                .init(scope: .global, fieldKey: "notes", version: 2, value: .text("Review"), updatedAt: .now),
                .init(scope: .collectionMember(collectionID: "project"), fieldKey: "status",
                      version: 1, value: .text("A"), updatedAt: .now)
            ]
            return id
        }
        _ = try await store.copySettings(.notes(false))
        try files.copyItem(at: folder, to: copy)
        try await store.didPerform(.copy, source: reference, output: LocalFiles.resource(at: copy, source: source))
        let state = await store.catalog
        let duplicate = try #require(state.files.first { $0.key != id })
        #expect(duplicate.value.tags == ["test"])
        #expect(duplicate.value.fields.map(\.fieldKey) == ["rating"])
        #expect(duplicate.value.field("rating")?.version == 1)
        #expect(duplicate.value.field("rating")?.value == .rating(5))
        try files.moveItem(at: folder, to: moved)
        try await store.didPerform(.rename, source: reference, output: LocalFiles.resource(at: moved, source: source))
        let current = await store.catalog
        #expect(current.current(id)?.address.local.path == LocalFiles.path(of: moved.appending(path: "A.txt")))
        #expect(current.files[id]?.fields.count == 3)
        #expect(current.files.count == 2)
    }
}
