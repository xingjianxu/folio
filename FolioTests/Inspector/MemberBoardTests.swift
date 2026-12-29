import Foundation
import Testing
@testable import Folio

@MainActor
struct MemberBoardTests {
    let repository = InMemoryAttributeRepository()
    let scope = AttributeScope.collectionMember(collectionID: "book")
    let boardID = UUID()

    private func field(_ id: String, readOnly: Bool = false) -> AttributeDefinitionRecord {
        AttributeDefinitionRecord(id: id, scope: scope, fieldKey: id, label: id, valueType: .singleSelect,
                                  readOnly: readOnly, options: [
            .init(id: "done", attributeID: id, label: "定稿", manualOrder: 1),
            .init(id: "review", attributeID: id, label: "待审", manualOrder: 0)
        ])
    }

    private func image(_ id: String, writable: Bool = true) -> BrowserItem {
        var resource = FolioResource()
        resource.id.objectID = id
        resource.capabilities.write = writable
        return BrowserItem(id: id, name: "Photo.jpg", kind: .file, resource: resource)
    }

    @Test func separatesProjectsAndVersionsForTheSameImage() async throws {
        let item = image("cover")
        let other = image("back")
        let session = AttributeSession(repository: repository)
        repository.define(field("priority"))
        repository.define(field("status"))
        repository.define(.init(id: "global", fieldKey: "status", label: "全局", valueType: .singleSelect))
        repository.define(.init(id: "title", scope: scope, fieldKey: "title", label: "标题", valueType: .text))
        repository.seed(itemKey: item.id, scope: scope, fieldKey: "status", value: .singleSelect("review"))
        repository.seed(itemKey: item.id, fieldKey: "status", value: .singleSelect("global"))
        func board(_ field: String? = nil) -> MemberBoard {
            MemberBoard(session: session, collectionID: "book", fieldID: field, items: [other, item], boardID: boardID)
        }
        let before = board()
        #expect(before.fields.map(\.id) == ["priority", "status"])
        #expect(before.lanes.map(\.label) == ["未设置", "待审", "定稿"])
        #expect(before.lanes.map(\.items.count) == [1, 1, 0])
        let card = try #require(before.card(for: item))
        let final = try #require(before.destination(for: item.id, offset: 1))
        #expect(!board("priority").accepts(card, in: final))
        #expect(board("removed").field == nil)
        #expect(await before.move(card, to: final))
        #expect(board().lanes.map(\.items.count) == [1, 0, 1])
        #expect(!board().accepts(card, in: before.lanes[0]))
        #expect(board().lanes[2].items.first?.id == item.id)
        #expect(session.selectionValue(for: "status", itemKeys: [item.id]) == .single(.singleSelect("global")))
        #expect(session.selectionValue(for: "priority", itemKeys: [item.id], scope: scope) == .empty)
    }

    @Test func rejectsReadOnlyForeignAndConflictingMoves() async throws {
        let session = AttributeSession(repository: repository)
        let item = image("cover")
        let locked = image("locked", writable: false)
        func board(_ id: UUID) -> MemberBoard {
            MemberBoard(session: session, collectionID: "book", fieldID: nil, items: [item, locked], boardID: id)
        }
        repository.define(field("status", readOnly: true))
        #expect(board(boardID).card(for: item) == nil)
        repository.define(field("status"))
        let snapshot = board(boardID)
        #expect(snapshot.card(for: locked) == nil)
        let card = try #require(snapshot.card(for: item))
        let target = snapshot.lanes[1]
        #expect(!board(UUID()).accepts(card, in: target))
        #expect(!snapshot.accepts(card, in: snapshot.lanes[0]))
        repository.seed(itemKey: item.id, scope: scope, fieldKey: "status", value: .singleSelect("done"))
        #expect(await !snapshot.move(card, to: target))
        #expect(session.conflict(for: "status", itemKeys: [item.id], scope: scope) != nil)
        #expect(board(boardID).lanes.map(\.items.count) == [1, 0, 1])
        repository.define(field("status", readOnly: true))
        #expect(!snapshot.accepts(card, in: target))
    }

    private final class Project: DirectoryClient {
        var items: [BrowserItem] = []
        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            var source = FolioSourceKey()
            source.instanceID = "test"
            source.sourceID = "local"
            return BrowserDirectory(location: .collection("book", source: source), name: "图鉴",
                                    items: items, collection: CollectionContents())
        }
    }

    @Test func savedBoardRestoresFieldAndSelectionAndReadsOlderSnapshots() async throws {
        let project = Project()
        project.items = [image("cover")]
        let browser = BrowserState(client: project)
        await browser.loadPending()
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        browser.select(["cover"])
        try views.saveAs("清单")
        let list = try #require(views.active)
        browser.viewKind = .board
        browser.boardFieldID = "status"
        try views.saveAs("进度")
        let board = try #require(views.active)
        try views.select(list.id)
        #expect(browser.boardFieldID == nil)
        try views.select(board.id)
        #expect(browser.boardFieldID == "status")
        #expect(browser.selectedIDs == ["cover"])
        let legacy = try JSONEncoder().encode(list.configuration)
        #expect(try JSONDecoder().decode(FileViewConfiguration.self, from: legacy).boardFieldID == nil)
        let edited = try #require(project.items.first)
        project.items = []
        browser.refreshCollection(afterEditing: edited, label: "状态")
        await browser.loadPending()
        #expect(browser.boardNotice?.contains("Photo.jpg") == true)
        #expect(browser.selectedIDs.isEmpty)
    }
}
