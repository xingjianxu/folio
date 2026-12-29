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

indirect enum SearchPredicate {
    case all([Self])
    case any([Self])
    case not(Self)
    case comparison([String: Any])

    private var object: [String: Any] {
        switch self {
        case let .all(items): ["op": "and", "items": items.map(\.object)]
        case let .any(items): ["op": "or", "items": items.map(\.object)]
        case let .not(item): ["op": "not", "item": item.object]
        case let .comparison(fields): fields
        }
    }

    func encoded() throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: ["version": 1, "predicate": object], options: [.sortedKeys])
        return String(decoding: bytes, as: UTF8.self)
    }

    static func text(_ field: String, mode: String, value: String, caseSensitive: Bool) -> Self {
        .comparison(["op": field, "mode": mode, "value": value, "case_sensitive": caseSensitive])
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
        case .name, .path:
            return .text(field.rawValue, mode: "contains", value: text, caseSensitive: false)
        case .fileExtension:
            return .comparison(["op": "extension", "one_of": [text]])
        case .tag:
            return .comparison(["op": "tag", "target": ["by": "name_or_alias", "value": text],
                                "include_descendants": includeDescendants])
        case .size:
            guard let bytes = UInt64(text) else { throw SearchProblem.condition(field.title) }
            return .comparison(["op": "size", "condition": ["cmp": "gte", "bytes": bytes]])
        case .rating:
            guard let rating = UInt8(text), rating <= 5 else { throw SearchProblem.condition(field.title) }
            return attribute("rating", condition: ["cmp": "gte", "value": ["type": "rating", "value": rating]])
        case .attributeText:
            return attribute(try customKey(), condition: ["cmp": "contains", "text": text])
        case .modifiedAfter, .createdAfter:
            let start = Calendar.current.startOfDay(for: date)
            guard let epoch = Int64(exactly: (start.timeIntervalSince1970 * 1000).rounded()) else {
                throw SearchProblem.condition(field.title)
            }
            return .comparison(["op": "time", "field": field == .modifiedAfter ? "modified" : "created",
                                "comparison": ["cmp": "at_or_after", "epoch_ms": epoch]])
        case .attributeNumber, .mediaWidth, .duration, .pageCount:
            guard let number = Double(text), number.isFinite, field.custom || number >= 0 else {
                throw SearchProblem.condition(field.title)
            }
            let key = try field.indexKey ?? customKey()
            return attribute(key, condition: ["cmp": "gte", "value": ["type": "number", "value": number]])
        case .kind:
            return .comparison(["op": "kind", "one_of": [kind.rawValue]])
        }
    }

    private func customKey() throws -> String {
        let key = attributeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.utf8.contains(0), key.utf8.count <= 256 else {
            throw SearchProblem.condition(field.title)
        }
        return key
    }

    private func attribute(_ key: String, condition: [String: Any]) -> SearchPredicate {
        .comparison(["op": "attribute", "attribute": ["scope": ["kind": "global"], "field_key": key],
                     "condition": condition])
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
        if let predicate = try predicate() { request.predicateJson = try predicate.encoded() }
        return request
    }

    func collectionRule(currentPath: Data?) throws -> String {
        var items: [SearchPredicate] = []
        if !term.isEmpty {
            guard target == .name || target == .path else { throw SearchProblem.indexOnly }
            items.append(.text(target.rawValue, mode: pattern.rawValue, value: term, caseSensitive: caseSensitive))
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
            try Self.pathPredicate($0) ?? .text("path", mode: "starts_with", value: "/", caseSensitive: true)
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
            .text("path", mode: "exact", value: path, caseSensitive: true),
            .text("path", mode: "starts_with", value: path + "/", caseSensitive: true)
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
