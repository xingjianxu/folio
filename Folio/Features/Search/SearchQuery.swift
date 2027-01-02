import Foundation

enum SearchCombination: String, CaseIterable, Identifiable, Codable {
    case all, any, none

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "全部满足"
        case .any: "任一满足"
        case .none: "全部不满足"
        }
    }

    func combine(_ items: [SearchPredicate]) -> SearchPredicate? {
        guard let first = items.first else { return nil }
        switch self {
        case .all: return items.count == 1 ? first : .all(items)
        case .any: return items.count == 1 ? first : .any(items)
        case .none: return .not(items.count == 1 ? first : .any(items))
        }
    }
}

indirect enum SearchPredicate: Hashable, Codable, Sendable {
    enum TextField: String, Codable, Hashable, Sendable {
        case name, path
    }

    enum TextMode: String, Codable, Hashable, Sendable {
        case contains, exact, fuzzy
        case startsWith = "starts_with"
        case endsWith = "ends_with"
        case wildcard, regex
    }

    enum ListField: String, Codable, Hashable, Sendable {
        case kind
        case `extension`
    }

    enum TagLookup: String, Codable, Hashable, Sendable {
        case id
        case nameOrAlias = "name_or_alias"
    }

    enum TimeField: String, Codable, Hashable, Sendable {
        case modified, created
    }

    enum ComparisonOperator: String, Codable, Hashable, Sendable {
        case eq, ne, lt, lte, gt, gte
        case at, before
        case atOrBefore = "at_or_before"
        case after
        case atOrAfter = "at_or_after"
    }

    enum AttributeOperator: String, Codable, Hashable, Sendable {
        case eq, ne, lt, lte, gt, gte
        case at, before
        case atOrBefore = "at_or_before"
        case after
        case atOrAfter = "at_or_after"
        case exists, missing, contains
    }

    enum AttributeScalar: Hashable, Sendable {
        case number(Double, type: String? = nil)
        case text(String, type: String? = nil)
        case bool(Bool, type: String? = nil)

        var numericValue: Double? {
            switch self {
            case .number(let n, _): n
            case .bool(let b, _): b ? 1 : 0
            case .text: nil
            }
        }

        var stringValue: String? {
            if case .text(let s, _) = self { return s }
            return nil
        }
    }

    case all([Self])
    case any([Self])
    case not(Self)
    case text(field: TextField, mode: TextMode, value: String, caseSensitive: Bool = false)
    case list(field: ListField, oneOf: [String], caseSensitive: Bool = false)
    case tag(by: TagLookup, value: String, includeDescendants: Bool = false)
    case size(comparison: ComparisonOperator, bytes: Double)
    case time(field: TimeField, comparison: ComparisonOperator, epochMS: Double)
    case attribute(fieldKey: String, comparison: AttributeOperator, text: String? = nil, value: AttributeScalar? = nil)

    private struct Envelope: Codable {
        let version: Int
        let predicate: SearchPredicate
    }

    private struct TagTarget: Codable {
        let by: String?
        let value: String
    }

    private struct SizeCondition: Codable {
        let cmp: ComparisonOperator
        let bytes: Double

        init(cmp: ComparisonOperator, bytes: Double) {
            self.cmp = cmp
            self.bytes = bytes
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(cmp, forKey: .cmp)
            if let exact = UInt64(exactly: bytes) {
                try container.encode(exact, forKey: .bytes)
            } else {
                try container.encode(bytes, forKey: .bytes)
            }
        }
    }

    private struct TimeCondition: Codable {
        let cmp: ComparisonOperator
        let epochMS: Double

        enum CodingKeys: String, CodingKey {
            case cmp
            case epochMS = "epoch_ms"
        }

        init(cmp: ComparisonOperator, epochMS: Double) {
            self.cmp = cmp
            self.epochMS = epochMS
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(cmp, forKey: .cmp)
            if let exact = Int64(exactly: epochMS) {
                try container.encode(exact, forKey: .epochMS)
            } else {
                try container.encode(epochMS, forKey: .epochMS)
            }
        }
    }

    private struct AttributeRef: Codable {
        struct Scope: Codable {
            let kind: String
        }
        let scope: Scope?
        let fieldKey: String

        enum CodingKeys: String, CodingKey {
            case scope
            case fieldKey = "field_key"
        }
    }

    private struct AttributeValueBox: Codable {
        let scalar: AttributeScalar

        enum CodingKeys: String, CodingKey {
            case type, value
        }

        init(_ scalar: AttributeScalar) {
            self.scalar = scalar
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decodeIfPresent(String.self, forKey: .type)
            if let bool = try? container.decode(Bool.self, forKey: .value) {
                scalar = .bool(bool, type: type)
            } else if let number = try? container.decode(Double.self, forKey: .value) {
                scalar = .number(number, type: type)
            } else if let text = try? container.decode(String.self, forKey: .value) {
                scalar = .text(text, type: type)
            } else {
                throw DecodingError.dataCorruptedError(
                    forKey: .value,
                    in: container,
                    debugDescription: "Unsupported attribute value"
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch scalar {
            case let .number(number, type):
                if let type { try container.encode(type, forKey: .type) }
                if let exact = Int64(exactly: number) {
                    try container.encode(exact, forKey: .value)
                } else {
                    try container.encode(number, forKey: .value)
                }
            case let .text(text, type):
                if let type { try container.encode(type, forKey: .type) }
                try container.encode(text, forKey: .value)
            case let .bool(bool, type):
                if let type { try container.encode(type, forKey: .type) }
                try container.encode(bool, forKey: .value)
            }
        }
    }

    private struct AttributeCondition: Codable {
        let cmp: AttributeOperator
        let text: String?
        let value: AttributeValueBox?
    }

    private enum CodingKeys: String, CodingKey {
        case op, items, item, mode, value
        case caseSensitive = "case_sensitive"
        case oneOf = "one_of"
        case target
        case includeDescendants = "include_descendants"
        case condition, field, comparison, attribute
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let op = try container.decode(String.self, forKey: .op)
        switch op {
        case "and":
            let items = try container.decode([Self].self, forKey: .items)
            guard !items.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .items, in: container, debugDescription: "Empty and items")
            }
            self = .all(items)
        case "or":
            let items = try container.decode([Self].self, forKey: .items)
            guard !items.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .items, in: container, debugDescription: "Empty or items")
            }
            self = .any(items)
        case "not":
            self = .not(try container.decode(Self.self, forKey: .item))
        case "name", "path":
            guard let field = TextField(rawValue: op) else {
                throw DecodingError.dataCorruptedError(forKey: .op, in: container, debugDescription: "Invalid text field")
            }
            let mode = try container.decode(TextMode.self, forKey: .mode)
            let value = try container.decode(String.self, forKey: .value)
            let sensitive = try container.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
            self = .text(field: field, mode: mode, value: value, caseSensitive: sensitive)
        case "kind", "extension":
            guard let field = ListField(rawValue: op) else {
                throw DecodingError.dataCorruptedError(forKey: .op, in: container, debugDescription: "Invalid list field")
            }
            let options = try container.decode([String].self, forKey: .oneOf)
            let sensitive = try container.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
            self = .list(field: field, oneOf: options, caseSensitive: sensitive)
        case "tag":
            let target = try container.decode(TagTarget.self, forKey: .target)
            let by: TagLookup = target.by == "id" ? .id : .nameOrAlias
            let descendants = try container.decodeIfPresent(Bool.self, forKey: .includeDescendants) ?? false
            self = .tag(by: by, value: target.value, includeDescendants: descendants)
        case "size":
            let condition = try container.decode(SizeCondition.self, forKey: .condition)
            self = .size(comparison: condition.cmp, bytes: condition.bytes)
        case "time":
            let rawField = try container.decodeIfPresent(String.self, forKey: .field)
            let field: TimeField = rawField == "created" ? .created : .modified
            let comparison = try container.decode(TimeCondition.self, forKey: .comparison)
            self = .time(field: field, comparison: comparison.cmp, epochMS: comparison.epochMS)
        case "attribute":
            let ref = try container.decode(AttributeRef.self, forKey: .attribute)
            let condition = try container.decode(AttributeCondition.self, forKey: .condition)
            self = .attribute(fieldKey: ref.fieldKey, comparison: condition.cmp,
                              text: condition.text, value: condition.value?.scalar)
        default:
            throw DecodingError.dataCorruptedError(forKey: .op, in: container, debugDescription: "Unsupported predicate op: \(op)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .all(items):
            try container.encode("and", forKey: .op)
            try container.encode(items, forKey: .items)
        case let .any(items):
            try container.encode("or", forKey: .op)
            try container.encode(items, forKey: .items)
        case let .not(item):
            try container.encode("not", forKey: .op)
            try container.encode(item, forKey: .item)
        case let .text(field, mode, value, caseSensitive):
            try container.encode(field.rawValue, forKey: .op)
            try container.encode(mode, forKey: .mode)
            try container.encode(value, forKey: .value)
            try container.encode(caseSensitive, forKey: .caseSensitive)
        case let .list(field, oneOf, caseSensitive):
            try container.encode(field.rawValue, forKey: .op)
            try container.encode(oneOf, forKey: .oneOf)
            if caseSensitive { try container.encode(caseSensitive, forKey: .caseSensitive) }
        case let .tag(by, value, includeDescendants):
            try container.encode("tag", forKey: .op)
            try container.encode(TagTarget(by: by.rawValue, value: value), forKey: .target)
            try container.encode(includeDescendants, forKey: .includeDescendants)
        case let .size(comparison, bytes):
            try container.encode("size", forKey: .op)
            try container.encode(SizeCondition(cmp: comparison, bytes: bytes), forKey: .condition)
        case let .time(field, comparison, epochMS):
            try container.encode("time", forKey: .op)
            try container.encode(field.rawValue, forKey: .field)
            try container.encode(TimeCondition(cmp: comparison, epochMS: epochMS), forKey: .comparison)
        case let .attribute(fieldKey, comparison, text, value):
            try container.encode("attribute", forKey: .op)
            try container.encode(AttributeRef(scope: .init(kind: "global"), fieldKey: fieldKey), forKey: .attribute)
            try container.encode(AttributeCondition(cmp: comparison, text: text, value: value.map(AttributeValueBox.init)),
                                 forKey: .condition)
        }
    }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Envelope(version: 1, predicate: self))
        return String(decoding: bytes, as: UTF8.self)
    }

    static func decode(from text: String) throws -> Self {
        guard !text.isEmpty, text.utf8.count <= 65_536 else { throw InformationError.invalid }
        do {
            let envelope = try JSONDecoder().decode(Envelope.self, from: Data(text.utf8))
            guard envelope.version == 1 else { throw InformationError.invalid }
            return envelope.predicate
        } catch {
            throw InformationError.invalid
        }
    }

    static func textPredicate(_ field: TextField, mode: TextMode, value: String, caseSensitive: Bool) -> Self {
        .text(field: field, mode: mode, value: value, caseSensitive: caseSensitive)
    }
}

enum SearchPattern: String, CaseIterable, Identifiable, Codable {
    case fuzzy, contains, exact, wildcard, regex

    var id: Self { self }

    var title: String {
        switch self {
        case .fuzzy: "模糊、拼音与首字母"
        case .contains: "包含"
        case .exact: "完全匹配"
        case .wildcard: "通配符"
        case .regex: "正则表达式"
        }
    }

    var criteria: FolioSearchText.Pattern {
        switch self {
        case .fuzzy: .fuzzy
        case .contains: .contains
        case .exact: .exact
        case .wildcard: .wildcard
        case .regex: .regex
        }
    }
}

enum SearchTextTarget: String, CaseIterable, Identifiable, Codable {
    case all, name, path, media, content

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "所有字段"
        case .name: "名称"
        case .path: "路径"
        case .media: "媒体元数据"
        case .content: "正文"
        }
    }

    var patternsApply: Bool { self == .all || self == .name || self == .path }

    var criteria: [FolioSearchText.Target] {
        switch self {
        case .all: []
        case .name: [.name]
        case .path: [.path]
        case .media: [.media]
        case .content: [.content]
        }
    }
}

enum SearchField: String, CaseIterable, Identifiable, Codable {
    case name, path, fileExtension, kind, tag, size, rating, attributeText, attributeNumber
    case modifiedAfter, createdAfter, mediaWidth, duration, pageCount

    var id: Self { self }

    var title: String {
        switch self {
        case .name: "名称包含"
        case .path: "路径包含"
        case .fileExtension: "扩展名是"
        case .kind: "项目类型"
        case .tag: "包含标签"
        case .size: "大小至少（字节）"
        case .rating: "评分至少"
        case .attributeText: "自定义文本包含"
        case .attributeNumber: "自定义数字至少"
        case .modifiedAfter: "修改日期从"
        case .createdAfter: "创建日期从"
        case .mediaWidth: "画面宽度至少（像素）"
        case .duration: "时长至少（毫秒）"
        case .pageCount: "页数至少"
        }
    }

    var custom: Bool { self == .attributeText || self == .attributeNumber }
    var usesDate: Bool { self == .modifiedAfter || self == .createdAfter }

    var indexKey: String? {
        switch self {
        case .mediaWidth: "media.width"
        case .duration: "media.duration_ms"
        case .pageCount: "media.page_count"
        default: nil
        }
    }
}

enum SearchItemKind: String, CaseIterable, Identifiable, Codable {
    case file, directory, symlink

    var id: Self { self }

    var title: String {
        switch self {
        case .file: "文件"
        case .directory: "文件夹"
        case .symlink: "符号链接"
        }
    }
}

struct SearchCriterion: Identifiable, Equatable, Codable {
    private(set) var id = UUID()
    var field = SearchField.name
    var value = ""
    var attributeKey = ""
    var kind = SearchItemKind.file
    var date = Date.now
    var includeDescendants = true

    func predicate() throws -> SearchPredicate {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard field == .kind || field.usesDate || (!text.isEmpty && !text.utf8.contains(0)) else {
            throw SearchProblem.condition(field.title)
        }
        switch field {
        case .name:
            return .textPredicate(.name, mode: .contains, value: text, caseSensitive: false)
        case .path:
            return .textPredicate(.path, mode: .contains, value: text, caseSensitive: false)
        case .fileExtension:
            return .list(field: .extension, oneOf: [text])
        case .tag:
            return .tag(by: .nameOrAlias, value: text, includeDescendants: includeDescendants)
        case .size:
            guard let bytes = UInt64(text) else { throw SearchProblem.condition(field.title) }
            return .size(comparison: .gte, bytes: Double(bytes))
        case .rating:
            guard let rating = UInt8(text), rating <= 5 else { throw SearchProblem.condition(field.title) }
            return .attribute(fieldKey: "rating", comparison: .gte, value: .number(Double(rating), type: "rating"))
        case .attributeText:
            return .attribute(fieldKey: try customKey(), comparison: .contains, text: text)
        case .modifiedAfter, .createdAfter:
            let start = Calendar.current.startOfDay(for: date)
            guard let epoch = Int64(exactly: (start.timeIntervalSince1970 * 1000).rounded()) else {
                throw SearchProblem.condition(field.title)
            }
            return .time(field: field == .modifiedAfter ? .modified : .created,
                         comparison: .atOrAfter, epochMS: Double(epoch))
        case .attributeNumber, .mediaWidth, .duration, .pageCount:
            guard let number = Double(text), number.isFinite, field.custom || number >= 0 else {
                throw SearchProblem.condition(field.title)
            }
            let key = try field.indexKey ?? customKey()
            return .attribute(fieldKey: key, comparison: .gte, value: .number(number, type: "number"))
        case .kind:
            return .list(field: .kind, oneOf: [kind.rawValue])
        }
    }

    private func customKey() throws -> String {
        let key = attributeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.utf8.contains(0), key.utf8.count <= 256 else {
            throw SearchProblem.condition(field.title)
        }
        return key
    }
}

struct SearchConditionGroup: Identifiable, Equatable, Codable {
    private(set) var id = UUID()
    var combination = SearchCombination.all
    var criteria = [SearchCriterion()]

    func predicate() throws -> SearchPredicate? {
        try combination.combine(criteria.map { try $0.predicate() })
    }
}

enum SearchScopeChoice: String, CaseIterable, Identifiable, Codable {
    case currentFolder, locations, indexedSource

    var id: Self { self }

    var title: String {
        switch self {
        case .currentFolder: "当前文件夹及子文件夹"
        case .locations: "指定文件夹"
        case .indexedSource: "本机已索引位置"
        }
    }
}

struct SearchDraft: Equatable, Codable {
    var text = ""
    var target = SearchTextTarget.all
    var pattern = SearchPattern.fuzzy
    var caseSensitive = false
    var scope = SearchScopeChoice.currentFolder
    var includedPaths = ""
    var excludedPaths = ""
    var traverse = false
    var combination = SearchCombination.all
    var groups: [SearchConditionGroup] = []

    var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var hasCriteria: Bool { !term.isEmpty || !groups.isEmpty }

    func makeRequest(source: FolioSourceKey, currentPath: Data?) throws -> FolioSearchRequest {
        let paths = try scopePaths(currentPath: currentPath)
        var request = FolioSearchRequest()
        request.scope.source = source
        request.scope.includePaths = paths.included
        request.scope.excludePaths = paths.excluded
        request.scope.traverseUnindexed = scope != .indexedSource && traverse
        guard term.utf8.count <= 1024, !term.utf8.contains(0) else { throw SearchProblem.condition("搜索词") }
        if !term.isEmpty {
            request.text.text = term
            request.text.targets = target.criteria
            request.text.pattern = pattern.criteria
            request.text.caseSensitive = caseSensitive
        }
        request.predicate = try predicate()
        return request
    }

    func collectionRule(currentPath: Data?) throws -> String {
        var items: [SearchPredicate] = []
        if !term.isEmpty {
            guard target == .name || target == .path else { throw SearchProblem.indexOnly }
            let textField: SearchPredicate.TextField = target == .name ? .name : .path
            let textMode: SearchPredicate.TextMode = switch pattern {
            case .fuzzy: .fuzzy
            case .contains: .contains
            case .exact: .exact
            case .wildcard: .wildcard
            case .regex: .regex
            }
            items.append(.textPredicate(textField, mode: textMode, value: term, caseSensitive: caseSensitive))
        }
        guard !groups.flatMap(\.criteria).contains(where: {
            $0.field.indexKey != nil || ($0.field.custom && $0.attributeKey.trimmingCharacters(in: .whitespaces).hasPrefix("media."))
        }) else { throw SearchProblem.indexOnly }
        if let predicate = try predicate() { items.append(predicate) }
        let paths = try scopePaths(currentPath: currentPath)
        if !paths.included.contains(Data("/".utf8)),
           let included = SearchCombination.any.combine(try paths.included.compactMap(Self.pathPredicate)) {
            items.append(included)
        }
        // The source root as an exclusion rejects every absolute address.
        let exclusions = try paths.excluded.map {
            try Self.pathPredicate($0) ?? .textPredicate(.path, mode: .startsWith, value: "/", caseSensitive: true)
        }
        if let excluded = SearchCombination.none.combine(exclusions) { items.append(excluded) }
        guard let rule = SearchCombination.all.combine(items) else { throw SearchProblem.emptyRule }
        return try rule.encoded()
    }

    private func predicate() throws -> SearchPredicate? {
        try combination.combine(groups.compactMap { try $0.predicate() })
    }

    private func scopePaths(currentPath: Data?) throws -> (included: [Data], excluded: [Data]) {
        let included: [Data]
        switch scope {
        case .currentFolder:
            guard let currentPath else { throw SearchProblem.missingFolder }
            included = [currentPath]
        case .locations:
            included = try Self.parsePaths(includedPaths)
            guard !included.isEmpty else { throw SearchProblem.missingFolder }
        case .indexedSource:
            included = []
        }
        return (included, try Self.parsePaths(excludedPaths))
    }

    private static func parsePaths(_ lines: String) throws -> [Data] {
        let paths = lines.split(whereSeparator: \.isNewline)
        guard paths.count <= 128 else { throw SearchProblem.invalidPath }
        return try paths.map { line in
            let parts = line.split(separator: "/")
            guard line.hasPrefix("/"), !line.utf8.contains(0), line.utf8.count <= 4096,
                  !parts.contains("."), !parts.contains("..") else { throw SearchProblem.invalidPath }
            return Data(("/" + parts.joined(separator: "/")).utf8)
        }
    }

    private static func pathPredicate(_ data: Data) throws -> SearchPredicate? {
        guard let path = String(data: data, encoding: .utf8) else { throw SearchProblem.unrepresentablePath }
        guard path != "/" else { return nil }
        return .any([
            .textPredicate(.path, mode: .exact, value: path, caseSensitive: true),
            .textPredicate(.path, mode: .startsWith, value: path + "/", caseSensitive: true)
        ])
    }
}

enum SearchProblem: LocalizedError {
    case condition(String), missingFolder, invalidPath, emptyRule, indexOnly, unrepresentablePath
    case offline, stale

    var errorDescription: String? {
        switch self {
        case let .condition(field): "请检查「\(field)」的值。"
        case .missingFolder: "请选择搜索文件夹。"
        case .invalidPath: "每行请输入一个绝对文件夹路径。"
        case .emptyRule: "请添加可保存的搜索条件。"
        case .indexOnly: "智能集合支持名称、路径和属性规则。正文和索引媒体条件只用于搜索。"
        case .unrepresentablePath: "这个原生路径无法写入集合规则。"
        case .offline: "搜索来源已离线。"
        case .stale: "搜索结果已失效。请重新搜索。"
        }
    }
}
