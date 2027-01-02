import Foundation

struct LocalTextMatch: Sendable {
    let query: String
    let pattern: String
    let options: String.CompareOptions
    private let regex: NSRegularExpression?
    private let foldedQuery: [Character]
    private let canMatchLatinTransform: Bool

    init(_ query: String, mode: String, sensitive: Bool = false) throws {
        guard query.utf8.count <= 1_024, !query.utf8.contains(0) else { throw InformationError.invalid }
        self.query = query
        self.pattern = mode
        options = sensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
        foldedQuery = Array(query.folding(options: options, locale: nil).filter { !$0.isWhitespace })
        canMatchLatinTransform = query.unicodeScalars.contains { scalar in
            (scalar.isASCII && scalar.properties.isAlphabetic) ||
                (0x00C0...0x024F).contains(scalar.value) ||
                (0x1E00...0x1EFF).contains(scalar.value)
        }
        let expression: String
        switch mode {
        case "regex": expression = query
        case "wildcard":
            expression = "^" + NSRegularExpression.escapedPattern(for: query)
                .replacingOccurrences(of: "\\*", with: ".*")
                .replacingOccurrences(of: "\\?", with: ".") + "$"
        case "contains", "exact", "fuzzy", "starts_with", "ends_with":
            regex = nil
            return
        default: throw InformationError.invalid
        }
        regex = try NSRegularExpression(pattern: expression, options: sensitive ? [] : [.caseInsensitive])
    }

    func range(in text: String) -> Range<String.Index>? {
        if let regex, let result = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            return Range(result.range, in: text)
        }
        if let literal = text.range(of: query, options: options) { return literal }
        guard pattern == "fuzzy" else { return nil }
        var start: String.Index?
        var position = text.startIndex
        for char in query where !char.isWhitespace {
            guard let next = text.range(of: String(char), options: options, range: position..<text.endIndex) else { return nil }
            start = start ?? next.lowerBound
            position = next.upperBound
        }
        return start.map { $0..<position }
    }

    func matches(_ text: String) -> Bool {
        if let regex { return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        switch pattern {
        case "exact": return text.compare(query, options: options) == .orderedSame
        case "starts_with": return text.range(of: query, options: options.union(.anchored)) != nil
        case "ends_with": return text.range(of: query, options: options.union([.anchored, .backwards])) != nil
        default: break
        }
        if text.range(of: query, options: options) != nil { return true }
        guard pattern == "fuzzy" else { return false }
        func accepts(_ value: String) -> Bool {
            guard !foldedQuery.isEmpty else { return true }
            var index = 0
            for char in value where char == foldedQuery[index] {
                index += 1
                if index == foldedQuery.count { return true }
            }
            return false
        }
        if accepts(text.folding(options: options, locale: nil)) { return true }
        guard canMatchLatinTransform,
              text.unicodeScalars.contains(where: { $0.value > 127 }),
              let pinyin = text.applyingTransform(.toLatin, reverse: false) else { return false }
        return accepts(pinyin.folding(options: options.union(.diacriticInsensitive), locale: nil))
    }
}

struct LibraryRule: Sendable {
    private typealias Test = @Sendable (FileRecord, [String: String], [String: Double]) -> Bool
    private let accepts: Test
    let usesMediaAttributes: Bool

    init(_ predicate: SearchPredicate) throws {
        var usesAttributes = false
        accepts = try Self.compile(predicate, depth: 0, usesAttributes: &usesAttributes)
        usesMediaAttributes = usesAttributes
    }

    init(_ text: String) throws {
        try self.init(SearchPredicate.decode(from: text))
    }

    func matches(_ file: FileRecord, tags: [String: String], media: [String: Double] = [:]) -> Bool {
        accepts(file, tags, media)
    }

    private static func compile(_ predicate: SearchPredicate, depth: Int, usesAttributes: inout Bool) throws -> Test {
        guard depth < 24 else { throw InformationError.invalid }
        switch predicate {
        case let .all(items):
            guard !items.isEmpty else { throw InformationError.invalid }
            let tests = try items.map { try compile($0, depth: depth + 1, usesAttributes: &usesAttributes) }
            return { item, tags, media in tests.allSatisfy { $0(item, tags, media) } }
        case let .any(items):
            guard !items.isEmpty else { throw InformationError.invalid }
            let tests = try items.map { try compile($0, depth: depth + 1, usesAttributes: &usesAttributes) }
            return { item, tags, media in tests.contains { $0(item, tags, media) } }
        case let .not(inner):
            let test = try compile(inner, depth: depth + 1, usesAttributes: &usesAttributes)
            return { !test($0, $1, $2) }
        case let .text(field, mode, value, caseSensitive):
            let match = try LocalTextMatch(value, mode: mode.rawValue, sensitive: caseSensitive)
            return { item, _, _ in
                match.matches(field == .name ? item.resource.displayName : String(decoding: item.resource.address.local.path, as: UTF8.self))
            }
        case let .list(field, options, caseSensitive):
            return { item, _, _ in
                let actual = field == .kind ? String(describing: item.resource.address.local.kind)
                    : (item.resource.displayName as NSString).pathExtension
                return options.contains { actual.compare($0, options: caseSensitive ? [] : .caseInsensitive) == .orderedSame }
            }
        case let .tag(by, value, includeDescendants):
            let lowerPrefix = value.lowercased() + "/"
            return { item, tags, _ in
                item.tags.contains { key in
                    if by == .id { return key == value }
                    guard let label = tags[key] else { return false }
                    return label.localizedCaseInsensitiveCompare(value) == .orderedSame ||
                        includeDescendants && label.lowercased().hasPrefix(lowerPrefix)
                }
            }
        case let .size(cmp, limit):
            let op = cmp.rawValue
            return { file, _, _ in file.resource.hasSizeBytes && compare(Double(file.resource.sizeBytes), op, limit) }
        case let .time(field, cmp, limit):
            let created = field == .created
            let op = cmp.rawValue
            return { file, _, _ in
                if created {
                    guard let url = try? LocalFiles.url(file.resource.address), let stat = try? LocalFiles.metadata(url) else { return false }
                    return compare(Double(stat.st_birthtimespec.tv_sec) * 1_000, op, limit)
                }
                return compare(Double(file.resource.modifiedUnixMillis), op, limit)
            }
        case let .attribute(key, cmp, text, value):
            usesAttributes = true
            let op = cmp.rawValue
            let expected = value?.numericValue
            let term = text ?? value?.stringValue
            return { item, _, media in
                if let number = media[key], let expected { return compare(number, op, expected) }
                let actual = item.field(key)?.value
                if cmp == .exists { return actual != nil }
                if cmp == .missing { return actual == nil }
                switch actual {
                case .text(let s), .date(let s), .singleSelect(let s), .url(let s), .color(let s):
                    guard let term else { return false }
                    return cmp == .contains ? s.localizedCaseInsensitiveContains(term) : s == term
                case .rating(let n): return expected.map { compare(Double(n), op, $0) } ?? false
                case .number(let n), .progress(let n): return expected.map { compare(n, op, $0) } ?? false
                case .boolean(let b): return expected == (b ? 1 : 0)
                default: return false
                }
            }
        }
    }

    private static func compare(_ value: Double, _ comparison: String, _ target: Double) -> Bool {
        switch comparison {
        case "eq", "at": value == target
        case "ne": value != target
        case "lt", "before": value < target
        case "lte", "at_or_before": value <= target
        case "gt", "after": value > target
        case "gte", "at_or_after": value >= target
        default: false
        }
    }
}
