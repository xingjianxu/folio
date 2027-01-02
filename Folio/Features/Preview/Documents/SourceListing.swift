import Foundation

/// Ranges use UTF-16 throughout, matching NSString, NSRegularExpression and the text system.
struct SourceListing: Sendable {
    enum Style: Sendable { case keyword, number, string, comment, tag }
    struct Token: Sendable {
        let range: NSRange
        let style: Style
    }

    static let lineLimit = 4096
    let id = UUID()
    let text: String
    let clipped: Bool
    let lines: [Int]
    private(set) var tokens: [Token] = []
    /// Opening row to the next visible row, zero-based. Keep both braces visible.
    private(set) var folds: [Int: Int] = [:]

    init(_ value: String, name: String) {
        let source = value as NSString
        var starts = [0]
        var end = 0
        while end < source.length {
            end = NSMaxRange(source.lineRange(for: NSRange(location: end, length: 0)))
            guard starts.count < Self.lineLimit, end < source.length else { break }
            starts.append(end)
        }
        lines = starts
        clipped = end < source.length
        text = clipped ? source.substring(to: end) : value
        let suffix = (name as NSString).pathExtension.lowercased()
        guard !text.isEmpty, !["txt", "log", "csv", "tsv"].contains(suffix) else { return }
        if ["md", "markdown"].contains(suffix) {
            scanHeadings()
        } else {
            scan(suffix)
        }
    }

    private static let keywords = Set("""
    actor as async await break case catch class const continue def default do else enum export extends
    false final fn for from func function guard if impl import in interface let match mod mut new nil
    null private protocol pub public return self static struct switch throw throws true try type typealias
    use var void while yield False None True
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let markup = try? NSRegularExpression(pattern: #"(?s)(<!--.*?(?:-->|\z))|(<\/?[\w:-]++[^<>]*+>)"#)
    private static let code = codePattern(comment: #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#)
    private static let script = codePattern(comment: #"#[^\r\n]*"#)

    private static func codePattern(comment: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: "(\(comment))|" +
            #"("(?:\\.|[^"\\\r\n])*+"?|'(?:\\.|[^'\\\r\n])*+'?)|(\b\d+(?:\.\d+)?)|(\b\w+)|([{}\[\]()])"#)
    }

    private mutating func scan(_ suffix: String) {
        let markup = ["html", "htm", "xhtml", "xml"].contains(suffix)
        let script = ["py", "sh", "rb", "toml", "yml", "yaml"].contains(suffix)
        guard let regex = markup ? Self.markup : script ? Self.script : Self.code else { return }
        let source = text as NSString
        var stack: [(String, Int)] = []
        var row = 0
        let pairs = ["}": "{", "]": "[", ")": "("]
        var matches: [NSTextCheckingResult] = []
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            if let match { matches.append(match) }
            if matches.count == 8192 { stop.pointee = true }
        }
        for match in matches {
            let range = match.range
            while row + 1 < lines.count && range.location >= lines[row + 1] { row += 1 }
            if match.range(at: 1).location != NSNotFound {
                tokens.append(Token(range: range, style: .comment))
            } else if markup {
                tokens.append(Token(range: range, style: .tag))
                let tag = source.substring(with: range)
                let name = tag.drop(while: { $0 == "<" || $0 == "/" }).prefix { !$0.isWhitespace && $0 != ">" }
                if tag.hasPrefix("</"), stack.last?.0 == String(name) {
                    close(stack.removeLast().1, at: row)
                } else if !tag.hasPrefix("</") && !tag.hasSuffix("/>") {
                    stack.append((String(name), row))
                }
            } else if match.range(at: 2).location != NSNotFound {
                tokens.append(Token(range: range, style: .string))
            } else if match.range(at: 3).location != NSNotFound {
                tokens.append(Token(range: range, style: .number))
            } else if match.range(at: 4).location != NSNotFound {
                if Self.keywords.contains(source.substring(with: range)) {
                    tokens.append(Token(range: range, style: .keyword))
                }
            } else {
                let symbol = source.substring(with: range)
                if let open = pairs[symbol] {
                    if stack.last?.0 == open { close(stack.removeLast().1, at: row) }
                } else {
                    stack.append((symbol, row))
                }
            }
        }
    }

    private mutating func close(_ opening: Int, at next: Int) {
        if next > opening + 1 { folds[opening] = next }
    }

    private mutating func scanHeadings() {
        let source = text as NSString
        var stack: [(depth: Int, row: Int)] = []
        for (row, start) in lines.enumerated() where source.character(at: start) == 35 {
            let range = source.lineRange(for: NSRange(location: start, length: 0))
            let line = source.substring(with: range)
            let depth = line.prefix(while: { $0 == "#" }).count
            guard depth <= 6, line.dropFirst(depth).first == " " else { continue }
            tokens.append(Token(range: range, style: .keyword))
            while let heading = stack.last, heading.depth >= depth { close(stack.removeLast().row, at: row) }
            stack.append((depth, row))
        }
        for heading in stack { close(heading.row, at: lines.count) }
    }

    func visibleRows(collapsed: Set<Int>) -> [Int] {
        var result = [Int]()
        var index = 0
        while index < lines.count {
            result.append(index)
            index = collapsed.contains(index) ? (folds[index] ?? index + 1) : index + 1
        }
        return result
    }
}
