import Foundation

struct LocalTextMatch: Sendable {
    let query: String
    let pattern: String
    let options: String.CompareOptions
    private let regex: NSRegularExpression?

    init(_ query: String, mode: String, sensitive: Bool = false) throws {
        guard query.utf8.count <= 1_024, !query.utf8.contains(0) else { throw InformationError.invalid }
        self.query = query
        self.pattern = mode
        options = sensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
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
        let target = query.folding(options: options, locale: nil).filter { !$0.isWhitespace }
        func accepts(_ value: String) -> Bool {
            var remaining = target[...]
            for char in value where char == remaining.first {
                remaining.removeFirst()
                if remaining.isEmpty { return true }
            }
            return remaining.isEmpty
        }
        if accepts(text.folding(options: options, locale: nil)) { return true }
        guard text.unicodeScalars.contains(where: { $0.value > 127 }),
              let pinyin = text.applyingTransform(.toLatin, reverse: false) else { return false }
        return accepts(pinyin.folding(options: options.union(.diacriticInsensitive), locale: nil))
    }
}

struct LibraryRule: Sendable {
    private typealias Test = @Sendable (FileRecord, [String: String], [String: Double]) -> Bool
    private typealias Object = [String: Any]
    private let accepts: Test

    init(_ text: String) throws {
        guard !text.isEmpty, text.utf8.count <= 65_536,
              let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object,
              object["version"] as? Int == 1, let item = object["predicate"] as? Object else { throw InformationError.invalid }
        accepts = try Self.compile(item, depth: 0)
    }

    func matches(_ file: FileRecord, tags: [String: String], media: [String: Double] = [:]) -> Bool {
        accepts(file, tags, media)
    }

    private static func compile(_ data: Object, depth: Int) throws -> Test {
        guard depth < 24, let operation = data["op"] as? String else { throw InformationError.invalid }
        let sensitive = data["case_sensitive"] as? Bool ?? false
        switch operation {
        case "and", "or":
            guard let list = data["items"] as? [Object], !list.isEmpty else { throw InformationError.invalid }
            let tests = try list.map { try compile($0, depth: depth + 1) }
            return { item, tags, media in
                operation == "and" ? tests.allSatisfy { $0(item, tags, media) } : tests.contains { $0(item, tags, media) }
            }
        case "not":
            guard let item = data["item"] as? Object else { throw InformationError.invalid }
            let test = try compile(item, depth: depth + 1)
            return { !test($0, $1, $2) }
        case "path", "name":
            guard let mode = data["mode"] as? String, let value = data["value"] as? String else { throw InformationError.invalid }
            let match = try LocalTextMatch(value, mode: mode, sensitive: sensitive)
            return { item, _, _ in
                match.matches(operation == "name" ? item.resource.displayName : String(decoding: item.resource.address.local.path, as: UTF8.self))
            }
        case "kind", "extension":
            guard let options = data["one_of"] as? [String] else { throw InformationError.invalid }
            return { item, _, _ in
                let actual = operation == "kind" ? String(describing: item.resource.address.local.kind)
                    : (item.resource.displayName as NSString).pathExtension
                return options.contains { actual.compare($0, options: sensitive ? [] : .caseInsensitive) == .orderedSame }
            }
        case "tag":
            guard let target = data["target"] as? [String: String], let value = target["value"] else { throw InformationError.invalid }
            let nested = data["include_descendants"] as? Bool == true
            return { item, tags, _ in
                item.tags.contains { key in
                    if target["by"] == "id" { return key == value }
                    guard let label = tags[key] else { return false }
                    return label.localizedCaseInsensitiveCompare(value) == .orderedSame ||
                        nested && label.lowercased().hasPrefix(value.lowercased() + "/")
                }
            }
        case "size":
            guard let spec = data["condition"] as? Object, let number = spec["bytes"] as? NSNumber,
                  let cmp = spec["cmp"] as? String else { throw InformationError.invalid }
            let limit = number.doubleValue
            return { file, _, _ in file.resource.hasSizeBytes && compare(Double(file.resource.sizeBytes), cmp, limit) }
        case "time":
            guard let spec = data["comparison"] as? Object, let date = spec["epoch_ms"] as? NSNumber,
                  let cmp = spec["cmp"] as? String else { throw InformationError.invalid }
            let created = data["field"] as? String == "created"
            let limit = date.doubleValue
            return { file, _, _ in
                if created {
                    guard let url = try? LocalFiles.url(file.resource.address), let stat = try? LocalFiles.metadata(url) else { return false }
                    return compare(Double(stat.st_birthtimespec.tv_sec) * 1_000, cmp, limit)
                }
                return compare(Double(file.resource.modifiedUnixMillis), cmp, limit)
            }
        case "attribute":
            guard let info = data["attribute"] as? Object, let key = info["field_key"] as? String,
                  let spec = data["condition"] as? Object, let cmp = spec["cmp"] as? String else { throw InformationError.invalid }
            let value = (spec["value"] as? Object)?["value"]
            let expected = (value as? NSNumber)?.doubleValue
            let term = spec["text"] as? String ?? value as? String
            return { item, _, media in
                if let number = media[key], let expected { return compare(number, cmp, expected) }
                let actual = item.field(key)?.value
                if cmp == "exists" { return actual != nil }
                if cmp == "missing" { return actual == nil }
                switch actual {
                case .text(let s), .date(let s), .singleSelect(let s), .url(let s), .color(let s):
                    guard let term else { return false }
                    return cmp == "contains" ? s.localizedCaseInsensitiveContains(term) : s == term
                case .rating(let n): return expected.map { compare(Double(n), cmp, $0) } ?? false
                case .number(let n), .progress(let n): return expected.map { compare(n, cmp, $0) } ?? false
                case .boolean(let b): return expected == (b ? 1 : 0)
                default: return false
                }
            }
        default: throw InformationError.invalid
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
