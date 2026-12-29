import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserTimelineTests {
    private let repository = InMemoryAttributeRepository()
    private let project = AttributeScope.collectionMember(collectionID: "book")
    private let zone = TimeZone(identifier: "America/Los_Angeles")!

    private func item(_ id: String, at time: Date? = nil) -> BrowserItem {
        BrowserItem(id: id, name: "Cover.jpg", kind: .file, modifiedAt: time)
    }

    private func projection(_ ids: [String], field: BrowserDateField = .attribute("period")) -> BrowserTimeline {
        BrowserTimeline(items: ids.map { item($0) }, field: field, session: AttributeSession(repository: repository),
                        project: project, timeZone: zone)
    }

    @Test func inclusiveRangeUsesLocalDaysAcrossDSTWithoutDuplicateRows() throws {
        repository.define(.init(id: "period", fieldKey: "dates", label: "周期", valueType: .range, readOnly: true))
        repository.seed(itemKey: "a", fieldKey: "dates", value: .range(start: "2026-03-07", end: "2026-03-09"))
        repository.seed(itemKey: "b", fieldKey: "dates", value: .range(start: "2026-03-08", end: "2026-03-08"))
        let model = projection(["b", "empty", "a", "a"])
        let all = try #require(model.axis(zoom: .all, anchor: nil))
        #expect(all.duration == 71 * 3600)
        #expect(model.label(all.start) == "2026-03-07")
        #expect(model.label(all.end) == "2026-03-10")
        #expect(model.events.map(\.id) == ["a", "b"])
        #expect(model.events[0].position(in: all) == 0...1)
        #expect(model.events[1].position(in: all) == (24.0 / 71)...(47.0 / 71))
        let day = try #require(model.axis(zoom: .day, anchor: model.events[1].start))
        #expect(day.duration == 23 * 3600)
        #expect(model.groups(in: day).flatMap(\.events).map(\.id) == ["a", "b"])
        #expect(model.events[0].position(in: day) == 0...1)
        #expect(model.missing.map(\.id) == ["empty"])
        let after = try #require(model.axis(zoom: .day, anchor: all.end))
        #expect(model.groups(in: after).isEmpty)
    }

    @Test func instantRangesRespectOffsetsSubsecondBoundsAndMidnight() throws {
        repository.define(.init(id: "period", fieldKey: "dates", label: "周期", valueType: .range))
        repository.seed(itemKey: "a", fieldKey: "dates",
                        value: .range(start: "2026-11-01T23:30:00.500-08:00", end: "2026-11-02T09:00:00Z"))
        repository.seed(itemKey: "b", fieldKey: "dates",
                        value: .range(start: "2026-11-01T01:00:00-07:00", end: "2026-11-02T08:00:00Z"))
        let model = projection(["a", "b"])
        let first = try #require(model.axis(zoom: .day, anchor: nil))
        #expect(first.duration == 25 * 3600)
        #expect(model.groups(in: first).count == 1)
        #expect(model.groups(in: first).first?.events.map(\.id) == ["b", "a"])
        let second = try #require(model.axis(zoom: .day, anchor: first.end))
        #expect(model.groups(in: second).flatMap(\.events).map(\.id) == ["a"])
        let event = try #require(model.events.last)
        #expect(event.end.timeIntervalSince(event.start) == 5399.5)
        #expect(event.position(in: first)?.upperBound == 1)
        #expect(event.position(in: second) == 0...(1.0 / 24))
        let all = try #require(model.axis(zoom: .all, anchor: nil))
        #expect(model.groups(in: all).flatMap(\.events).count == 2)
    }

    @Test func pointsAtLocalMidnightAreCountedOnceAndNeverSynthesized() throws {
        let midnight = try Date("2026-06-01T07:00:00Z", strategy: .iso8601)
        let items = [item("b", at: midnight), item("empty"), item("a", at: midnight.addingTimeInterval(-1))]
        let model = BrowserTimeline(items: items, field: .modified, session: nil, project: nil, timeZone: zone)
        let may = try #require(model.axis(zoom: .month, anchor: nil))
        let june = try #require(model.axis(zoom: .month, anchor: midnight))
        #expect(may.end == june.start)
        #expect(model.groups(in: may).flatMap(\.events).map(\.id) == ["a"])
        #expect(model.groups(in: june).flatMap(\.events).map(\.id) == ["b"])
        #expect(model.events.last?.position(in: june) == 0...0)
        #expect(model.missing.map(\.id) == ["empty"])
        let blank = BrowserTimeline(items: items, field: .created, session: nil, project: nil, timeZone: zone)
        #expect(blank.missing.count == 3)
        #expect(blank.axis(zoom: .year, anchor: midnight) == nil)
    }

    @Test func scopedFieldsStaySeparateAndInvalidValuesDoNotBorrowFileTimes() throws {
        repository.define(.init(id: "global", fieldKey: "due", label: "交付", valueType: .dateTime))
        repository.define(.init(id: "local", scope: project, fieldKey: "due", label: "交付", valueType: .date))
        repository.define(.init(id: "period", fieldKey: "dates", label: "周期", valueType: .range))
        repository.define(.init(id: "memo", fieldKey: "memo", label: "备注", valueType: .text))
        repository.seed(itemKey: "a", fieldKey: "due", value: .dateTime(try Date("2028-02-29T00:00:00Z", strategy: .iso8601)))
        repository.seed(itemKey: "a", scope: project, fieldKey: "due", value: .date("2028-02-29"))
        repository.seed(itemKey: "a", fieldKey: "dates", value: .range(start: "2", end: "5"))
        repository.seed(itemKey: "b", fieldKey: "dates", value: .range(start: "2026-03-02", end: "2026-03-01"))
        let local = projection(["a"], field: .attribute("local"))
        #expect(local.fields.count == 3)
        #expect(local.title == "项目 · 交付")
        #expect(local.events.first?.label == "2028-02-29")
        let global = projection(["a"], field: .attribute("global"))
        #expect(global.events.first?.label == "2028-02-28 16:00:00")
        #expect(projection(["a", "b"]).missing.count == 2)
        #expect(!projection(["a"], field: .attribute("removed")).available)
    }

    @Test func namedViewsPreserveZoomAndIdentityAndReadOlderConfigurations() throws {
        let browser = BrowserState(items: [item("a"), item("b")])
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        let legacy = try JSONEncoder().encode(browser.viewConfiguration)
        #expect(try JSONDecoder().decode(FileViewConfiguration.self, from: legacy).timeline == nil)
        browser.select(["b"])
        try views.saveAs("列表")
        let list = try #require(views.active)
        let settings = TimelineConfiguration(field: .attribute("period"), zoom: .month)
        browser.viewKind = .timeline
        browser.timeline = settings
        try views.saveAs("排期")
        let timeline = try #require(views.active)
        try views.select(list.id)
        #expect(browser.timeline == nil)
        try views.select(timeline.id)
        #expect(browser.presentedKind == .timeline)
        #expect(browser.timeline == settings)
        #expect(browser.selectedIDs == ["b"])
        let saved = try JSONEncoder().encode(browser.viewConfiguration)
        #expect(try JSONDecoder().decode(FileViewConfiguration.self, from: saved).timeline == settings)
    }
}
