import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserCalendarTests {
    let repository = InMemoryAttributeRepository()
    let scope = AttributeScope.collectionMember(collectionID: "book")

    private func file(_ id: String, writable: Bool = true) -> BrowserItem {
        var resource = FolioResource()
        resource.id.objectID = "resource-" + id
        resource.capabilities.write = writable
        return BrowserItem(id: id, name: "Cover.jpg", kind: .file, resource: resource)
    }

    @Test func leapDayMovesOnlyProjectDateAndListReadsConfirmedValues() async throws {
        let session = AttributeSession(repository: repository)
        let item = file("cover")
        let other = file("draft")
        let key = AttributeSession.itemKey(for: item)
        repository.define(.init(id: "global", fieldKey: "due", label: "截止日期", valueType: .date))
        repository.define(.init(id: "project", scope: scope, fieldKey: "due", label: "截止日期", valueType: .date))
        repository.define(.init(id: "text", fieldKey: "memo", label: "备注", valueType: .text))
        repository.seed(itemKey: key, fieldKey: "due", value: .date("2028-04-01"))
        repository.seed(itemKey: key, scope: scope, fieldKey: "due", value: .date("2028-02-29"))
        func projection(_ id: String = "project") -> BrowserCalendar {
            BrowserCalendar(items: [other, item], field: .attribute(id), session: session, project: scope,
                            timeZone: TimeZone(secondsFromGMT: -28800)!)
        }
        let model = projection()
        #expect(model.fields.map(\.id) == ["global", "project"])
        #expect(model.unscheduled.map(\.id) == [other.id])
        #expect(model.column?.values == [item.id: "2028-02-29"])
        let day = try #require(model.day(of: item.id))
        #expect(model.label(for: day) == "2028-02-29")
        let grid = model.grid(for: day)
        #expect(grid.count == 42)
        #expect(model.calendar.component(.weekday, from: grid[0]) == model.calendar.firstWeekday)
        let march = try #require(grid.first { model.label(for: $0) == "2028-03-01" })
        let card = try #require(model.card(for: item))
        #expect(await !projection("global").move(card, item: item, to: march))
        #expect(await model.move(card, item: item, to: march))
        #expect(projection().scheduled[march]?.first?.id == item.id)
        #expect(projection().column?.values == [item.id: "2028-03-01"])
        #expect(projection("global").column?.values == [item.id: "2028-04-01"])
        let moved = try #require(projection().card(for: item))
        #expect(await projection().move(moved, item: item, to: nil))
        #expect(projection().unscheduled.map(\.id) == [other.id, item.id])
        #expect(projection().column?.values.isEmpty == true)
        #expect(projection("removed").column == nil)
    }

    @Test func dateTimeKeepsLocalClockAcrossDaylightSavingChange() async throws {
        let session = AttributeSession(repository: repository)
        let item = file("cover")
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let original = try #require(ISO8601DateFormatter().date(from: "2026-03-08T07:30:45Z"))
        let expected = try #require(ISO8601DateFormatter().date(from: "2026-03-09T06:30:45Z"))
        repository.define(.init(id: "time", fieldKey: "time", label: "拍摄", valueType: .dateTime))
        let key = AttributeSession.itemKey(for: item)
        repository.seed(itemKey: key, fieldKey: "time", value: .dateTime(original))
        let model = BrowserCalendar(items: [item], field: .attribute("time"), session: session, project: nil, timeZone: zone)
        let start = try #require(model.day(of: item.id))
        #expect(model.label(for: start) == "2026-03-07")
        let target = model.calendar.startOfDay(for: expected)
        let card = try #require(model.card(for: item))
        #expect(await model.move(card, item: item, to: target))
        #expect(session.selectionValue(for: "time", itemKeys: [key]) == .single(.dateTime(expected)))
    }

    @Test func missingReadOnlyAndStaleFieldsCannotMove() async throws {
        let session = AttributeSession(repository: repository)
        let item = file("cover")
        let locked = file("locked", writable: false)
        let key = AttributeSession.itemKey(for: item)
        repository.define(.init(id: "locked", fieldKey: "sent", label: "送达", valueType: .dateTime, readOnly: true))
        repository.define(.init(id: "due", fieldKey: "due", label: "截止日期", valueType: .date))
        func projection(_ field: BrowserDateField) -> BrowserCalendar {
            BrowserCalendar(items: [item, locked], field: field, session: session, project: nil)
        }
        for field in [BrowserDateField.modified, .created, .attribute("locked")] {
            let model = projection(field)
            #expect(model.card(for: item) == nil)
            #expect(model.unscheduled.count == 2)
        }
        let model = projection(.attribute("due"))
        #expect(model.card(for: locked) == nil)
        let card = try #require(model.card(for: item))
        let day = model.calendar.startOfDay(for: Date())
        repository.seed(itemKey: key, fieldKey: "due", value: .date("2027-01-01"))
        #expect(await !model.move(card, item: item, to: day))
        #expect(session.conflict(for: "due", itemKeys: [key]) != nil)
        #expect(projection(.attribute("due")).column?.values[item.id] == "2027-01-01")
    }

    private final class Collection: DirectoryClient {
        var items: [BrowserItem] = []
        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            var source = FolioSourceKey()
            source.instanceID = "test"
            source.sourceID = "local"
            return BrowserDirectory(location: .collection("book", source: source), name: "图鉴",
                                    items: items, collection: CollectionContents())
        }
    }

    @Test func leavingFilteredCollectionClearsSelectionAndExplainsWhy() async {
        let client = Collection()
        let item = file("cover")
        client.items = [item]
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.select([item.id])
        client.items = []
        browser.refreshCollection(afterEditing: item, label: "日期")
        await browser.loadPending()
        #expect(browser.boardNotice?.contains(item.name) == true)
        #expect(browser.boardNotice?.contains("日期已更新") == true)
        #expect(browser.selectedIDs.isEmpty)
    }

    @Test func namedViewRestoresFieldAndSelectionAndReadsLegacyView() throws {
        let browser = BrowserState(items: [file("cover")])
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        browser.select(["cover"])
        let legacy = try JSONEncoder().encode(browser.viewConfiguration)
        #expect(try JSONDecoder().decode(FileViewConfiguration.self, from: legacy).calendarField == nil)
        try views.saveAs("列表")
        let list = try #require(views.active)
        browser.viewKind = .calendar
        browser.calendarField = .attribute("due")
        try views.saveAs("日历")
        let calendar = try #require(views.active)
        try views.select(list.id)
        #expect(browser.calendarField == nil)
        try views.select(calendar.id)
        #expect(browser.calendarField == .attribute("due"))
        #expect(browser.selectedIDs == ["cover"])
    }

    @Test func calendarCacheReusesModelAndHandlesEmptyAndExtremeDates() {
        let session = AttributeSession(repository: repository)
        let utc = TimeZone(secondsFromGMT: 0)!
        let cache = BrowserCalendar.Cache()

        // Empty items and extreme dates never crash.
        let empty = cache.model(items: [], field: .modified, session: session, project: nil, timeZone: utc)
        #expect(empty.scheduled.isEmpty && empty.unscheduled.isEmpty)
        #expect(cache.buildCount == 1)

        var past = file("past")
        past.modifiedAt = Date.distantPast
        var future = file("future")
        future.modifiedAt = Date.distantFuture
        let items = [past, future]
        let first = cache.model(items: items, field: .modified, session: session, project: nil, timeZone: utc)
        #expect(cache.buildCount == 2)
        #expect(first.scheduled.count == 2)

        // Same buffer and equal copy both hit cache.
        _ = cache.model(items: items, field: .modified, session: session, project: nil, timeZone: utc)
        let copied = Array(items)
        _ = cache.model(items: copied, field: .modified, session: session, project: nil, timeZone: utc)
        #expect(cache.buildCount == 2)

        // Field, timeZone, item mutation, and session revision invalidate cache.
        _ = cache.model(items: items, field: .created, session: session, project: nil, timeZone: utc)
        #expect(cache.buildCount == 3)
        _ = cache.model(items: items, field: .created, session: session, project: nil,
                        timeZone: TimeZone(secondsFromGMT: 3600)!)
        #expect(cache.buildCount == 4)
        var modified = items
        modified[0] = BrowserItem(id: items[0].id, name: "Renamed.jpg", kind: .file,
                                  modifiedAt: items[0].modifiedAt, resource: items[0].resource)
        _ = cache.model(items: modified, field: .created, session: session, project: nil,
                        timeZone: TimeZone(secondsFromGMT: 3600)!)
        #expect(cache.buildCount == 5)
        session.refreshSnapshot()
        _ = cache.model(items: modified, field: .created, session: session, project: nil,
                        timeZone: TimeZone(secondsFromGMT: 3600)!)
        #expect(cache.buildCount == 6)

        // Invalid civil date strings land in unscheduled without crashing.
        repository.define(.init(id: "due", fieldKey: "due", label: "截止", valueType: .date))
        let badInputs = ["2027-02-29", "not-a-date", "", "2026-13-40"]
        let badItems = badInputs.enumerated().map { idx, text -> BrowserItem in
            let row = file("bad-\(idx)")
            repository.seed(itemKey: AttributeSession.itemKey(for: row), fieldKey: "due", value: .date(text))
            return row
        }
        let badModel = cache.model(items: badItems, field: .attribute("due"), session: session, project: nil, timeZone: utc)
        #expect(badModel.scheduled.isEmpty)
        #expect(badModel.unscheduled.count == badInputs.count)
    }
}
