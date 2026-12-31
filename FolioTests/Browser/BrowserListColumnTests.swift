import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserListColumnTests {
    @Test func sharedColumnPlanClampsScrollAndAdaptsToPaneChanges() {
        let columns = FileViewColumn.allCases.map { FileListColumn(.standard($0)) }
        func plan(_ width: CGFloat, offset: CGFloat = 0, split: Bool = false,
                  automatic: Bool = true, flat: Bool = false) -> BrowserListLayout {
            BrowserListLayout(width: width, columns: columns, split: split,
                              automatic: automatic, flat: flat, separatesFocus: false,
                              horizontalOffset: offset)
        }
        #expect(plan(420).shown.count == 2)
        #expect(plan(420, split: true).shown.map(\.id) == [.standard(.size)])
        let scrolled = plan(420, offset: 900)
        #expect(scrolled.offset == scrolled.overflow)
        #expect(scrolled.extra == scrolled.offset)
        #expect(scrolled.shown == columns)
        #expect(plan(750, offset: 900).offset == 0)
        #expect(plan(300, automatic: false).shown == columns)
        #expect(plan(300, automatic: false).extra > 0)
        #expect(plan(520, offset: 100, flat: true).shown.map(\.id) == [.standard(.size)])
        #expect(plan(839, offset: 100, flat: true).overflow == 0)
        #expect(plan(840, flat: true).shown.count == 2)
    }

    @Test func archiveColumnsAdaptAndKeepExplicitLocalWidthsWithoutEditingParent() {
        let parent = BrowserState(items: [])
        let child = BrowserState(archiveOwner: parent)
        let columns = child.archiveListColumns
        #expect(columns == parent.viewConfiguration.listColumns + ArchiveColumn.columns)
        func plan(_ width: CGFloat, offset: CGFloat = 0) -> BrowserListLayout {
            BrowserListLayout(width: width, columns: columns, split: true, automatic: true,
                              flat: false, separatesFocus: true, horizontalOffset: offset)
        }
        #expect(plan(420).shown.map(\.id) == [.standard(.size)])
        #expect(plan(420, offset: 900).shown == columns)
        #expect(plan(900).shown == columns)
        let size = FileListColumn(.standard(.size), width: 130)
        let layout = [FileListColumn(.attribute("rating")), size]
        parent.listLayout = layout
        child.inheritArchiveColumns(from: parent)
        #expect(child.archiveListColumns == [size])
        child.listLayout = [FileListColumn(.archive(.packed), width: 120)]
        #expect(parent.listLayout == layout)
    }

    @Test func archiveColumnsSortByValueAndKeepUnknownRatiosLast() {
        func row(_ id: String, _ size: UInt64, _ packed: UInt64?, _ encrypted: Bool) -> BrowserItem {
            var file = FolioResource()
            file.sizeBytes = size
            file.archivePackedBytes = packed
            file.archiveEncrypted = encrypted
            return BrowserItem(id: id, name: id, kind: .file, resource: file)
        }
        let items = [row("a", 100, 30, false), row("b", 20, 19, true),
                     row("c", 0, 0, false), row("d", 20, nil, false)]
        #expect(ArchiveColumn.ratio.label(for: items[2].resource) == "—")
        #expect(ArchiveColumn.packed.label(for: items[3].resource) == "—")
        let browser = BrowserState(archiveOwner: nil)
        func sorted() -> [String] { browser.sortSpec.apply(to: items).map(\.id) }
        browser.sortByColumn(.archive(.packed), defaultDirection: .desc)
        #expect(sorted() == ["a", "b", "c", "d"])
        browser.sortByColumn(.archive(.packed))
        #expect(sorted() == ["c", "b", "a", "d"])
        browser.sortByColumn(.archive(.ratio), defaultDirection: .desc)
        #expect(sorted() == ["b", "a", "c", "d"])
        browser.sortByColumn(.archive(.encrypted))
        #expect(sorted() == ["a", "c", "d", "b"])
        #expect(browser.sortSpec.keys.count == 4)
    }

    @Test func narrowSplitReservesSpaceForFileNames() {
        let columns = [FileListColumn(.standard(.size)), FileListColumn(.standard(.kind)),
                       FileListColumn(.standard(.modified)), FileListColumn(.attribute("rating"))]
        func visible(_ width: CGFloat, split: Bool = true) -> [FileListColumn.ID] {
            columns.filter { $0.fits(available: width, split: split) }.map(\.id)
        }

        #expect(visible(299) == [.attribute("rating")])
        #expect(visible(300) == [.standard(.size), .attribute("rating")])
        #expect(visible(420) == [.standard(.size), .attribute("rating")])
        #expect(visible(420, split: false) == [.standard(.size), .standard(.kind), .attribute("rating")])
        #expect(visible(510) == columns.map(\.id))
    }

    #if os(macOS)
    @Test func onlyReadableImageFilesRequestListThumbnails() {
        var resource = FolioResource()
        resource.capabilities.read = true
        let photo = BrowserItem(id: "a", name: "Photo.JPEG", kind: .file, resource: resource)
        #expect(photo.supportsListThumbnail)
        #expect(!BrowserItem(id: "b", name: "Photo.png", kind: .directory, resource: resource).supportsListThumbnail)
        #expect(!BrowserItem(id: "c", name: "Photo.png.txt", kind: .file, resource: resource).supportsListThumbnail)
        resource.capabilities.read = false
        #expect(!BrowserItem(id: "d", name: "Photo.png", kind: .file, resource: resource).supportsListThumbnail)
        #expect(!BrowserItem(id: "e", name: "Photo.png", kind: .file).supportsListThumbnail)
    }
    #endif

    @Test func savesOnlyColumnChangesAndRestoresEachLayoutBySourceAndViewID() throws {
        let suite = "ListColumns." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedViewStore(defaults: defaults)
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let views = try #require(BrowserViews(browser: browser, store: store))
        let normal = [FileListColumn(.standard(.size), width: 92), FileListColumn(.attribute("one"), width: 200)]
        let review = [FileListColumn(.attribute("one"), width: 80), FileListColumn(.standard(.modified))]
        try views.setListLayout(normal, viewID: nil)
        try views.saveAs("审阅")
        let first = try #require(views.active)
        browser.updateFilter("Photo")
        try views.setListLayout(review, viewID: first.id)
        #expect(views.active?.configuration.filter == first.configuration.filter)
        #expect(browser.filterQuery == "Photo")
        try views.saveAs("照片")
        let second = try #require(views.active)
        try views.setListLayout([], viewID: second.id)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.setListLayout(nil, viewID: first.id) }
        try views.select(first.id)
        #expect(browser.viewConfiguration.listColumns == review)
        try views.select(nil)
        #expect(browser.viewConfiguration.listColumns == normal)
        let restored = SavedViewStore(defaults: defaults)
        #expect(restored.standardView(for: views.source)?.listLayout == normal)
        #expect(restored.namedViews(for: views.source).map(\.configuration.listLayout) == [review, []])
        #expect(browser.navigate(to: SampleDirectorySource.empty))
        #expect(browser.listLayout == nil)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try views.setListLayout([], viewID: nil) }
    }

    @Test func legacyCalendarAndBoardColumnsAndMalformedWidths() throws {
        let old = FileViewConfiguration(columns: [.size], boardFieldID: "status", calendarField: .attribute("date"))
        let data = try JSONEncoder().encode(old)
        var restored = try JSONDecoder().decode(FileViewConfiguration.self, from: data)
        #expect(restored.listColumns.map(\.id) == [.attribute("status"), .attribute("date"), .standard(.size)])
        var malformed = FileListColumn(.attribute("date"))
        malformed.width = -100
        restored.listLayout = [malformed, malformed]
        #expect(restored.listColumns == [FileListColumn(.attribute("date"), width: 56)])
    }

    @Test func readsConfirmedBoardValuesByIdentityAndNeverDisplaysARejectedDraft() async throws {
        let repository = InMemoryAttributeRepository()
        let session = AttributeSession(repository: repository)
        let project = AttributeScope.collectionMember(collectionID: "book")
        let status = AttributeDefinitionRecord(id: "state", scope: project, fieldKey: "status",
            label: "状态", valueType: .singleSelect, options: [
                .init(id: "review", attributeID: "state", label: "待审", manualOrder: 0),
                .init(id: "done", attributeID: "state", label: "定稿", manualOrder: 1)
            ])
        let global = AttributeDefinitionRecord(id: "global", fieldKey: "status", label: "状态", valueType: .text)
        let formula = AttributeDefinitionRecord(id: "total", fieldKey: "total", label: "总计", valueType: .formula)
        for field in [status, global, formula] { repository.define(field) }
        var resource = FolioResource()
        resource.id.objectID = "key"
        resource.capabilities.write = true
        let item = BrowserItem(id: "one", name: "Cover", kind: .file, resource: resource)
        resource.id.objectID = "other"
        resource.capabilities.write = false
        let other = BrowserItem(id: "two", name: "Cover", kind: .file, resource: resource)
        repository.seed(itemKey: "key", fieldKey: "status", value: .text("未发布"))
        let board = MemberBoard(session: session, collectionID: "book", fieldID: status.id,
                                items: [item, other], boardID: UUID())
        let card = try #require(board.card(for: item))
        #expect(await board.move(card, to: board.lanes[1]))
        #expect(session.columnText(for: item, field: status) == "待审")
        #expect(session.columnText(for: other, field: status) == "—")
        #expect(session.canEditColumn(for: item, field: status, project: project))
        #expect(!session.canEditColumn(for: item, field: status, project: nil))
        #expect(!session.canEditColumn(for: other, field: status, project: project))
        #expect(!session.canEditColumn(for: item, field: formula, project: project))
        #expect(await !session.applyField("status", value: .singleSelect("done"), to: ["key"],
                                          scope: project, explicitExpectedVersions: ["key": 0]))
        #expect(session.errorMessage != nil)
        #expect(session.columnText(for: item, field: status) == "待审")
        #expect(await session.applyField("status", value: .singleSelect("done"), to: ["key"], scope: project))
        #expect(session.columnText(for: item, field: status) == "定稿")
        #expect(session.columnText(for: item, field: global) == "未发布")
        #expect(session.columnText(for: other, field: status) == "—")
        var readOnly = status
        readOnly.readOnly = true
        repository.define(readOnly)
        #expect(!session.canEditColumn(for: item, field: status, project: project))
    }
}
