import Foundation

/// File times are always read-only. Persist an attribute's identity, never its
/// label or key (a project and a global definition may share both).
enum BrowserDateField: Hashable, Codable {
    case modified, created, attribute(String)
}

enum CivilDateFormatting {
    static func parseDay(_ text: String, in calendar: Calendar) -> Date? {
        let utf8 = text.utf8
        guard utf8.count == 10 else { return nil }
        var index = utf8.startIndex
        func takeByte() -> UInt8 {
            let byte = utf8[index]
            index = utf8.index(after: index)
            return byte
        }
        func takeDigits(_ count: Int) -> Int? {
            var value = 0
            for _ in 0..<count {
                let byte = takeByte()
                guard byte >= 0x30 && byte <= 0x39 else { return nil }
                value = value * 10 + Int(byte - 0x30)
            }
            return value
        }
        guard let year = takeDigits(4), year >= 1,
              takeByte() == 0x2D,
              let month = takeDigits(2), (1...12).contains(month),
              takeByte() == 0x2D,
              let day = takeDigits(2), (1...31).contains(day) else { return nil }
        guard let value = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return nil
        }
        let check = calendar.dateComponents([.year, .month, .day], from: value)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return calendar.startOfDay(for: value)
    }

    static func formatDay(_ date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = parts.year, let m = parts.month, let d = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func formatDateTime(_ date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let y = parts.year, let m = parts.month, let d = parts.day,
              let h = parts.hour, let min = parts.minute, let s = parts.second else { return "" }
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d", y, m, d, h, min, s)
    }
}

@MainActor
struct BrowserCalendar {
    @MainActor
    final class Cache {
        private struct Key: Equatable {
            let field: BrowserDateField
            let sessionID: ObjectIdentifier?
            let sessionRevision: Int?
            let project: AttributeScope?
            let timeZone: TimeZone
            let firstWeekday: Int
        }

        private var lastKey: Key?
        private var cachedItems: [BrowserItem] = []
        private var cachedModel: BrowserCalendar?
        #if DEBUG
        private(set) var buildCount = 0
        #endif

        func model(
            items: [BrowserItem],
            field: BrowserDateField,
            session: AttributeSession?,
            project: AttributeScope?,
            timeZone: TimeZone = .current
        ) -> BrowserCalendar {
            let key = Key(
                field: field,
                sessionID: session.map(ObjectIdentifier.init),
                sessionRevision: session?.revision,
                project: project,
                timeZone: timeZone,
                firstWeekday: Calendar.current.firstWeekday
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
            let built = BrowserCalendar(items: items, field: field, session: session,
                                        project: project, timeZone: timeZone)
            #if DEBUG
            buildCount += 1
            #endif
            lastKey = key
            cachedItems = items
            cachedModel = built
            return built
        }

        private static func itemsMatch(_ lhs: [BrowserItem], _ rhs: [BrowserItem]) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).allSatisfy { a, b in
                a.id == b.id && a.name == b.name && a.modifiedAt == b.modifiedAt
                    && a.createdAt == b.createdAt && a.resource?.id == b.resource?.id
                    && a.resource?.capabilities.write == b.resource?.capabilities.write
            }
        }
    }

    struct Card: Equatable {
        let itemID: BrowserItem.ID
        let fieldID: String
        let version: UInt64
        let originalTime: Date?
    }

    let calendar: Calendar
    let fields: [AttributeDefinitionRecord]
    let field: BrowserDateField
    let definition: AttributeDefinitionRecord?
    let title: String
    let column: BrowserAttributeColumn?
    private let session: AttributeSession?
    private var cards: [BrowserItem.ID: Card] = [:]
    private var days: [BrowserItem.ID: Date] = [:]
    private(set) var scheduled: [Date: [BrowserItem]] = [:]
    private(set) var unscheduled: [BrowserItem] = []

    init(items: [BrowserItem], field: BrowserDateField, session: AttributeSession?,
         project: AttributeScope?, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = timeZone
        calendar.firstWeekday = Calendar.current.firstWeekday
        self.calendar = calendar
        // A date-only value represents the same civil day in every time zone.
        // Date-time values, including file times, represent an instant.
        self.session = session
        self.field = field
        var definitions = session?.definitions() ?? []
        if let project, let session { definitions += session.definitions(scope: project) }
        let fields = definitions.filter { $0.valueType == .date || $0.valueType == .dateTime }
        self.fields = fields
        switch field {
        case .modified:
            definition = nil
            title = "修改时间"
        case .created:
            definition = nil
            title = "创建时间"
        case let .attribute(id):
            definition = fields.first { $0.id == id }
            title = definition.map(Self.label) ?? "选择日期属性"
        }
        let states = definition.flatMap {
            session?.fieldStateMap(itemKeys: AttributeSession.itemKeys(for: items), scope: $0.scope)
        }
        var labels = [BrowserItem.ID: String]()
        for item in items {
            let instant: Date?
            switch field {
            case .modified: instant = item.modifiedAt
            case .created: instant = item.createdAt
            case .attribute:
                guard let definition else { continue }
                let state = states?[AttributeSession.itemKey(for: item)]?[definition.fieldKey]
                switch state?.value {
                case let .date(text): instant = CivilDateFormatting.parseDay(text, in: calendar)
                case let .dateTime(date): instant = date
                default: instant = nil
                }
                labels[item.id] = state?.value?.displayText(using: definition)
                if !definition.readOnly, item.resource?.capabilities.write == true {
                    cards[item.id] = Card(itemID: item.id, fieldID: definition.id, version: state?.version ?? 0,
                                          originalTime: instant)
                }
            }
            if let instant {
                let day = calendar.startOfDay(for: instant)
                days[item.id] = day
                scheduled[day, default: []].append(item)
            } else {
                unscheduled.append(item)
            }
        }
        if let definition {
            column = BrowserAttributeColumn(id: definition.id, title: title,
                                            width: definition.valueType == .date ? 96 : 144, values: labels)
        } else {
            column = nil
        }
    }

    nonisolated static func label(_ field: AttributeDefinitionRecord) -> String {
        field.scope == .global ? field.label : "项目 · " + field.label
    }

    func day(of id: BrowserItem.ID) -> Date? { days[id] }
    func card(for item: BrowserItem) -> Card? { cards[item.id] }
    func label(for day: Date) -> String { CivilDateFormatting.formatDay(day, in: calendar) }

    /// Always include drop targets from both neighbouring months, even when
    /// the first of the month is also the first day of the week.
    func grid(for date: Date) -> [Date] {
        guard let first = calendar.dateInterval(of: .month, for: date)?.start else { return [] }
        let offset = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 6) % 7 + 1
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0 - offset, to: first) }
    }

    func move(_ card: Card, item: BrowserItem, to day: Date?) async -> Bool {
        guard let session, let definition, cards[item.id] == card, days[item.id] != day,
              item.resource?.capabilities.write == true,
              session.repository.definition(scope: definition.scope, fieldKey: definition.fieldKey) == definition
        else { return false }
        let value: AttributeValue?
        if let day {
            if definition.valueType == .date {
                value = .date(label(for: day))
            } else if let original = card.originalTime {
                let start = calendar.startOfDay(for: original)
                guard let delta = calendar.dateComponents([.day], from: start, to: day).day,
                      let moved = calendar.date(byAdding: .day, value: delta, to: original),
                      calendar.isDate(moved, inSameDayAs: day) else { return false }
                value = .dateTime(moved)
            } else {
                value = .dateTime(day)
            }
        } else {
            value = nil
        }
        let key = AttributeSession.itemKey(for: item)
        return await session.applyField(definition.fieldKey, value: value, to: [key], scope: definition.scope,
                                        explicitExpectedVersions: [key: card.version])
    }
}
