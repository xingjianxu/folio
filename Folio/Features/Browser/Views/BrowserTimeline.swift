import Foundation

struct TimelineConfiguration: Equatable, Codable {
    var field: BrowserDateField = .modified
    var zoom: Zoom = .all

    enum Zoom: String, Codable, CaseIterable {
        case all, year, month, day

        var title: String {
            switch self {
            case .all: "全部"
            case .year: "年"
            case .month: "月"
            case .day: "日"
            }
        }

        var unit: Calendar.Component? {
            switch self {
            case .all: nil
            case .year: .year
            case .month: .month
            case .day: .day
            }
        }
    }
}

@MainActor
struct BrowserTimeline {
    @MainActor
    final class Cache {
        private struct Key: Equatable {
            let field: BrowserDateField
            let sessionID: ObjectIdentifier?
            let sessionRevision: Int?
            let project: AttributeScope?
            let timeZone: TimeZone
        }

        private var lastKey: Key?
        private var cachedItems: [BrowserItem] = []
        private var cachedModel: BrowserTimeline?
        private var cachedGroups: (axis: DateInterval, groups: [BrowserTimeline.Group])?
        #if DEBUG
        private(set) var buildCount = 0
        private(set) var groupsBuildCount = 0
        #endif

        func model(
            items: [BrowserItem],
            field: BrowserDateField,
            session: AttributeSession?,
            project: AttributeScope?,
            timeZone: TimeZone = .current
        ) -> BrowserTimeline {
            let key = Key(
                field: field,
                sessionID: session.map(ObjectIdentifier.init),
                sessionRevision: session?.revision,
                project: project,
                timeZone: timeZone
            )
            if let cached = cachedModel, lastKey == key {
                if BrowserState.hasSameArrayStorage(items, cachedItems) {
                    return cached
                }
                if Self.itemsMatch(items, cachedItems) {
                    cachedItems = items
                    return cached
                }
            }
            let built = BrowserTimeline(items: items, field: field, session: session,
                                        project: project, timeZone: timeZone)
            #if DEBUG
            buildCount += 1
            #endif
            lastKey = key
            cachedItems = items
            cachedModel = built
            cachedGroups = nil
            return built
        }

        func groups(in axis: DateInterval, model: BrowserTimeline) -> [BrowserTimeline.Group] {
            if let cached = cachedGroups, cached.axis == axis {
                return cached.groups
            }
            let computed = model.groups(in: axis)
            #if DEBUG
            groupsBuildCount += 1
            #endif
            cachedGroups = (axis, computed)
            return computed
        }

        private static func itemsMatch(_ lhs: [BrowserItem], _ rhs: [BrowserItem]) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).allSatisfy { a, b in
                a.id == b.id && a.name == b.name && a.modifiedAt == b.modifiedAt
                    && a.createdAt == b.createdAt && a.resource?.id == b.resource?.id
            }
        }
    }

    struct Event: Identifiable {
        let item: BrowserItem
        let start: Date
        let end: Date
        let label: String
        var id: BrowserItem.ID { item.id }

        /// The viewport is half-open. A midnight point belongs to the new day,
        /// a bar ending there belongs only to the preceding day.
        func position(in axis: DateInterval) -> ClosedRange<Double>? {
            guard axis.duration > 0, start < axis.end,
                  end > axis.start || start == axis.start else { return nil }
            let left = max(start, axis.start).timeIntervalSince(axis.start) / axis.duration
            let right = min(end, axis.end).timeIntervalSince(axis.start) / axis.duration
            return left...right
        }
    }

    struct Group: Identifiable {
        let id: Date
        let events: [Event]
    }

    let fields: [AttributeDefinitionRecord]
    let title: String
    let available: Bool
    let calendar: Calendar
    let events: [Event]
    let missing: [BrowserItem]

    init(items: [BrowserItem], field: BrowserDateField, session: AttributeSession?,
         project: AttributeScope?, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar

        var definitions = session?.definitions() ?? []
        if let project, let session { definitions += session.definitions(scope: project) }
        fields = definitions.filter { [.date, .dateTime, .range].contains($0.valueType) }
        let definition: AttributeDefinitionRecord?
        switch field {
        case .modified, .created:
            definition = nil
            title = field == .modified ? "修改时间" : "创建时间"
            available = true
        case let .attribute(id):
            definition = fields.first { $0.id == id }
            title = definition.map(BrowserCalendar.label) ?? "选择时间属性"
            available = definition != nil
        }

        let states = definition.flatMap {
            session?.fieldStateMap(itemKeys: AttributeSession.itemKeys(for: items), scope: $0.scope)
        }
        func day(_ text: String) -> Date? {
            CivilDateFormatting.parseDay(text, in: calendar)
        }
        func instant(_ text: String) -> Date? {
            (try? Date(text, strategy: .iso8601)) ??
                (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
        }
        func event(for item: BrowserItem) -> Event? {
            let value: AttributeValue?
            switch field {
            case .modified: value = item.modifiedAt.map(AttributeValue.dateTime)
            case .created: value = item.createdAt.map(AttributeValue.dateTime)
            case .attribute:
                guard let definition else { return nil }
                value = states?[AttributeSession.itemKey(for: item)]?[definition.fieldKey]?.value
            }
            switch value {
            case let .dateTime(time):
                return Event(item: item, start: time, end: time,
                             label: CivilDateFormatting.formatDateTime(time, in: calendar))
            case let .date(text):
                guard let start = day(text) else { return nil }
                return Event(item: item, start: start, end: start, label: text)
            case let .range(lower, upper):
                // Civil ranges include the entire final day, even across DST.
                if let start = day(lower), let last = day(upper), start <= last,
                   let end = calendar.dateInterval(of: .day, for: last)?.end {
                    return Event(item: item, start: start, end: end, label: lower + " 至 " + upper)
                }
                guard let start = instant(lower), let end = instant(upper), start <= end else { return nil }
                return Event(item: item, start: start, end: end,
                             label: CivilDateFormatting.formatDateTime(start, in: calendar) + " 至 " + CivilDateFormatting.formatDateTime(end, in: calendar))
            default: return nil
            }
        }
        var timed = [Event]()
        var missing = [BrowserItem]()
        var seen = Set<BrowserItem.ID>()
        for item in items where seen.insert(item.id).inserted {
            if let event = event(for: item) { timed.append(event) } else { missing.append(item) }
        }
        events = timed.sorted { $0.start < $1.start }
        self.missing = missing
    }

    func label(_ day: Date) -> String { CivilDateFormatting.formatDay(day, in: calendar) }

    func axis(zoom: TimelineConfiguration.Zoom, anchor: Date?) -> DateInterval? {
        guard let first = events.first else { return nil }
        if let unit = zoom.unit {
            return calendar.dateInterval(of: unit, for: anchor ?? first.start)
        }
        // Include the whole day of the last point without adding an extra
        // empty day after an interval whose right edge is midnight.
        let end = events.map { event in
            if event.end > event.start, event.end == calendar.startOfDay(for: event.end) { return event.end }
            return calendar.dateInterval(of: .day, for: event.end)?.end ?? event.end
        }.max() ?? first.end
        return DateInterval(start: calendar.startOfDay(for: first.start), end: end)
    }

    func groups(in axis: DateInterval) -> [Group] {
        let visible = events.filter { $0.position(in: axis) != nil }
        let days = Dictionary(grouping: visible) { calendar.startOfDay(for: $0.start) }
        return days.map { Group(id: $0.key, events: $0.value) }.sorted { $0.id < $1.id }
    }
}
