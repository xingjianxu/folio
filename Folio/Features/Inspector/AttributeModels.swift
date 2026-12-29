import Foundation
import SwiftUI

/// Scopes attribute definitions and values per `docs/data-model.md#属性与作用域`.
enum AttributeScope: Hashable, Codable, Sendable {
    case global
    case collectionMember(collectionID: String)

    var canonicalKey: String {
        switch self {
        case .global:
            "global"
        case let .collectionMember(collectionID):
            "collection_member:\(collectionID)"
        }
    }

    var label: String {
        switch self {
        case .global:
            "全局属性"
        case .collectionMember:
            "当前项目属性"
        }
    }
}

/// Supported values for persistent attributes.
enum AttributeValueType: String, CaseIterable, Codable, Sendable {
    case text
    case number
    case boolean
    case date
    case dateTime = "datetime"
    case range
    case url
    case color
    case rating
    case progress
    case singleSelect = "single_select"
    case multiSelect = "multi_select"
    case relation
    case formula
}

/// Stable persisted option for `single_select` and `multi_select` attributes.
struct AttributeOptionRecord: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let attributeID: String
    var label: String
    var colorHex: String?
    var manualOrder: Int64

    var tint: Color {
        guard let colorHex, let color = AttributeColorParser.color(from: colorHex) else {
            return .accentColor
        }
        return color
    }
}

/// Attribute definition driving dynamic editor rendering in the Inspector.
struct AttributeDefinitionRecord: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let instanceID: String
    let scope: AttributeScope
    let fieldKey: String
    var label: String
    let valueType: AttributeValueType
    var description: String?
    var readOnly: Bool
    var isMultiline: Bool
    var options: [AttributeOptionRecord]
    let formulaExpression: String?
    let updatedUnixMillis: Int64?

    init(
        id: String,
        instanceID: String = "local",
        scope: AttributeScope = .global,
        fieldKey: String,
        label: String,
        valueType: AttributeValueType,
        description: String? = nil,
        readOnly: Bool = false,
        isMultiline: Bool = false,
        options: [AttributeOptionRecord] = [],
        formulaExpression: String? = nil,
        updatedUnixMillis: Int64? = nil
    ) {
        self.id = id
        self.instanceID = instanceID
        self.scope = scope
        self.fieldKey = fieldKey
        self.label = label
        self.valueType = valueType
        self.description = description
        self.readOnly = readOnly
        self.isMultiline = isMultiline
        self.options = options
        self.formulaExpression = formulaExpression
        self.updatedUnixMillis = updatedUnixMillis
    }
}

/// Select values store stable option IDs rather than display labels.
enum AttributeValue: Equatable, Codable, Sendable {
    case text(String)
    case number(Double)
    case boolean(Bool)
    case date(String)
    case dateTime(Date)
    case range(start: String, end: String)
    case url(String)
    case color(String)
    case rating(Int)
    case progress(Double)
    case singleSelect(String)
    case multiSelect([String])
    case relation(InspectorRelationTargetKey)

    var valueType: AttributeValueType {
        switch self {
        case .text: .text
        case .number: .number
        case .boolean: .boolean
        case .date: .date
        case .dateTime: .dateTime
        case .range: .range
        case .url: .url
        case .color: .color
        case .rating: .rating
        case .progress: .progress
        case .singleSelect: .singleSelect
        case .multiSelect: .multiSelect
        case .relation: .relation
        }
    }

    func displayText(using definition: AttributeDefinitionRecord) -> String {
        switch self {
        case let .text(text):
            return text.isEmpty ? "（空）" : text
        case let .number(number):
            return Self.formatNumber(number)
        case let .boolean(flag):
            return flag ? "是" : "否"
        case let .date(date):
            return date
        case let .dateTime(date):
            return date.formatted(date: .numeric, time: .shortened)
        case let .range(start, end):
            return "\(start) 至 \(end)"
        case let .url(url):
            return url
        case let .color(hex):
            return hex
        case let .rating(stars):
            return "\(stars) 星"
        case let .progress(percent):
            return "\(Int(percent.rounded()))%"
        case let .singleSelect(optionID):
            return definition.options.first { $0.id == optionID }?.label ?? optionID
        case let .multiSelect(optionIDs):
            let labels = optionIDs.map { id in
                definition.options.first { $0.id == id }?.label ?? id
            }
            return labels.isEmpty ? "（无）" : labels.joined(separator: "、")
        case let .relation(target):
            return target.kind == .file ? "文件关联" : "集合关联"
        }
    }

    static func formatNumber(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1_000_000_000 {
            return String(Int(value))
        }
        return String(format: "%g", value)
    }
}

/// Persisted typed attribute value (including tombstones when `value == nil`).
struct AttributeFieldState: Equatable, Codable, Sendable {
    let scope: AttributeScope
    let fieldKey: String
    let version: UInt64
    let value: AttributeValue?
    let updatedAt: Date
}

/// Optimistic-concurrency update for a single attribute field.
struct AttributeFieldUpdate: Equatable, Sendable {
    let scope: AttributeScope
    let fieldKey: String
    let expectedVersion: UInt64
    let value: AttributeValue?
}

/// Field-level patch targeting one selected resource.
struct AttributeBatchItemPatch: Equatable, Sendable {
    let itemKey: String
    let updates: [AttributeFieldUpdate]
}

/// Version conflict reported when a field's persisted version differs from expected.
struct AttributeFieldConflict: Equatable, Sendable {
    let itemKey: String
    let scope: AttributeScope
    let fieldKey: String
    let expectedVersion: UInt64
    let current: AttributeFieldState?
}

/// Outcome of an atomic multi-selection patch.
enum AttributeBatchPatchResult: Equatable, Sendable {
    case applied([(itemKey: String, fields: [AttributeFieldState])])
    case conflict([AttributeFieldConflict])

    static func == (lhs: AttributeBatchPatchResult, rhs: AttributeBatchPatchResult) -> Bool {
        switch (lhs, rhs) {
        case let (.applied(l), .applied(r)):
            guard l.count == r.count else { return false }
            return zip(l, r).allSatisfy { $0.itemKey == $1.itemKey && $0.fields == $1.fields }
        case let (.conflict(l), .conflict(r)):
            return l == r
        default:
            return false
        }
    }
}

/// Tristate aggregate value across the current selection.
enum AttributeSelectionValue: Equatable, Sendable {
    case empty
    case single(AttributeValue)
    case mixed
}

/// Tristate option state for multi-select checkboxes/chips across a selection.
enum AttributeOptionSelectionState: Equatable, Sendable {
    case none
    case mixed
    case all

    var symbolName: String {
        switch self {
        case .none: "square"
        case .mixed: "minus.square.fill"
        case .all: "checkmark.square.fill"
        }
    }

    var accessibilityValue: String {
        switch self {
        case .none: "未选"
        case .mixed: "部分已选"
        case .all: "已选"
        }
    }
}

/// Preserved draft and latest snapshot surfaced when a concurrent write conflicts.
struct AttributeConflictState: Equatable, Sendable {
    let patches: [AttributeBatchItemPatch]
    let draftValue: AttributeValue?
    let draftText: String?
    let latestVersions: [String: UInt64]
    let latestValues: [String: AttributeValue?]
    let message: String
}

enum AttributeRepositoryError: Error, LocalizedError, Equatable, Sendable {
    case readOnly(fieldKey: String, label: String)
    case definitionNotFound(scope: AttributeScope, fieldKey: String)
    case typeMismatch(fieldKey: String, expected: AttributeValueType, found: AttributeValueType)
    case invalidValue(reason: String)
    case invalidOption(fieldKey: String, optionID: String)
    case emptyUpdate
    case duplicateFieldUpdate(fieldKey: String)
    case crossInstanceReference(expected: String, found: String)

    var errorDescription: String? {
        switch self {
        case let .readOnly(_, label):
            "「\(label)」为只读字段，不能修改"
        case let .definitionNotFound(_, fieldKey):
            "未找到属性定义「\(fieldKey)」"
        case let .typeMismatch(fieldKey, expected, found):
            "字段「\(fieldKey)」类型不匹配（期望 \(expected.rawValue)，收到 \(found.rawValue)）"
        case let .invalidValue(reason):
            reason
        case let .invalidOption(fieldKey, optionID):
            "字段「\(fieldKey)」包含无效选项（\(optionID)）"
        case .emptyUpdate:
            "没有需要提交的属性变更"
        case let .duplicateFieldUpdate(fieldKey):
            "重复提交了字段「\(fieldKey)」"
        case let .crossInstanceReference(expected, found):
            "实例不匹配（期望 \(expected)，收到 \(found)）"
        }
    }
}

enum AttributeDateCodec {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func format(_ date: Date) -> String {
        formatter.string(from: date)
    }

    static func parse(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count == 10 else { return nil }
        guard let date = formatter.date(from: trimmed) else { return nil }
        return formatter.string(from: date) == trimmed ? date : nil
    }
}

enum AttributeColorParser {
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let hex = String(trimmed.dropFirst())
        guard hex.allSatisfy(\.isHexDigit) else { return nil }
        switch hex.count {
        case 3:
            let expanded = hex.map { "\($0)\($0)" }.joined().uppercased()
            return "#\(expanded)"
        case 6, 8:
            return "#\(hex.uppercased())"
        default:
            return nil
        }
    }

    static func color(from hex: String) -> Color? {
        guard let normalized = normalize(hex) else { return nil }
        let raw = String(normalized.dropFirst())
        guard let value = UInt64(raw, radix: 16) else { return nil }
        if raw.count == 6 {
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return Color(red: r, green: g, blue: b)
        } else {
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return Color(red: r, green: g, blue: b, opacity: a)
        }
    }

    static let presets: [(name: String, hex: String)] = [
        ("红", "#E04F5F"),
        ("橙", "#F28B30"),
        ("黄", "#E8B931"),
        ("绿", "#3DA86E"),
        ("蓝", "#3A86E8"),
        ("紫", "#8C63E6"),
        ("灰", "#8A8F98"),
    ]
}

enum AttributeValueValidator {
    static func validate(_ value: AttributeValue, definition: AttributeDefinitionRecord) throws -> AttributeValue {
        guard value.valueType == definition.valueType else {
            throw AttributeRepositoryError.typeMismatch(
                fieldKey: definition.fieldKey,
                expected: definition.valueType,
                found: value.valueType
            )
        }
        switch value {
        case let .text(text):
            if text.utf8.contains(0) {
                throw AttributeRepositoryError.invalidValue(reason: "文本不能包含空字符")
            }
            return .text(text)
        case let .number(number):
            guard number.isFinite else {
                throw AttributeRepositoryError.invalidValue(reason: "数字必须为有限值")
            }
            return .number(number == 0 ? 0 : number)
        case .boolean, .dateTime, .relation:
            return value
        case let .date(string):
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AttributeDateCodec.parse(trimmed) != nil else {
                throw AttributeRepositoryError.invalidValue(reason: "日期格式需为 YYYY-MM-DD")
            }
            return .date(trimmed)
        case let .range(start, end):
            let s = start.trimmingCharacters(in: .whitespacesAndNewlines)
            let e = end.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let startDate = AttributeDateCodec.parse(s),
                  let endDate = AttributeDateCodec.parse(e) else {
                throw AttributeRepositoryError.invalidValue(reason: "日期范围格式需为 YYYY-MM-DD")
            }
            guard endDate >= startDate else {
                throw AttributeRepositoryError.invalidValue(reason: "结束日期不能早于开始日期")
            }
            return .range(start: s, end: e)
        case let .url(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: trimmed),
                  let scheme = components.scheme?.lowercased(),
                  !scheme.isEmpty else {
                throw AttributeRepositoryError.invalidValue(reason: "请输入包含协议的有效 URL（如 https://）")
            }
            if (scheme == "http" || scheme == "https"), (components.host ?? "").isEmpty {
                throw AttributeRepositoryError.invalidValue(reason: "HTTP/HTTPS URL 必须包含主机名")
            }
            return .url(trimmed)
        case let .color(raw):
            guard let normalized = AttributeColorParser.normalize(raw) else {
                throw AttributeRepositoryError.invalidValue(reason: "颜色需为 #RGB、#RRGGBB 或 #RRGGBBAA")
            }
            return .color(normalized)
        case let .rating(stars):
            guard (1...5).contains(stars) else {
                throw AttributeRepositoryError.invalidValue(reason: "评分需在 1 到 5 星之间，清除请使用清空操作")
            }
            return .rating(stars)
        case let .progress(percent):
            guard percent.isFinite, (0...100).contains(percent) else {
                throw AttributeRepositoryError.invalidValue(reason: "进度需在 0% 到 100% 之间")
            }
            return .progress(percent == 0 ? 0 : percent)
        case let .singleSelect(optionID):
            guard definition.options.contains(where: { $0.id == optionID }) else {
                throw AttributeRepositoryError.invalidOption(fieldKey: definition.fieldKey, optionID: optionID)
            }
            return .singleSelect(optionID)
        case let .multiSelect(optionIDs):
            let validIDs = Set(definition.options.map(\.id))
            var seen = Set<String>()
            var normalized: [String] = []
            for optionID in optionIDs {
                guard validIDs.contains(optionID) else {
                    throw AttributeRepositoryError.invalidOption(fieldKey: definition.fieldKey, optionID: optionID)
                }
                if seen.insert(optionID).inserted {
                    normalized.append(optionID)
                }
            }
            return .multiSelect(normalized)
        }
    }
}
