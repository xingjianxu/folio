import Foundation

/// File times are always read-only. Persist an attribute's identity, never its
/// label or key (a project and a global definition may share both).
enum BrowserDateField: Hashable, Codable {
    case modified, created, attribute(String)
}

@MainActor
struct BrowserCalendar {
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
    private let formatter: DateFormatter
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
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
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
                case let .date(text): instant = formatter.date(from: text)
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
    func label(for day: Date) -> String { formatter.string(from: day) }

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
