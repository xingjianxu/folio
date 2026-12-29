import Foundation

enum CopyListFormat: String, CaseIterable, Codable {
    case lines, spaces, commas, csv, json, markdown

    var title: String {
        switch self {
        case .lines: "换行分隔"
        case .spaces: "空格分隔"
        case .commas: "逗号分隔"
        case .csv: "CSV"
        case .json: "JSON"
        case .markdown: "Markdown 表格"
        }
    }

    /// One selection item is one value, even when its name contains a newline.
    func render(_ rows: [String], header: String) -> String? {
        switch self {
        case .lines: return rows.joined(separator: "\n")
        case .spaces: return rows.joined(separator: " ")
        case .commas: return rows.joined(separator: ", ")
        case .csv:
            return rows.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                .joined(separator: "\r\n")
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            guard let data = try? encoder.encode(rows) else { return nil }
            return String(decoding: data, as: UTF8.self)
        case .markdown:
            return ([Self.markdownRow(header), "| --- |"] + rows.map(Self.markdownRow)).joined(separator: "\n")
        }
    }

    private static func markdownRow(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: #"([\\|*_\x60~\[\]])"#, with: #"\\$1"#, options: .regularExpression)
            .replacingOccurrences(of: #"\r\n?|\n"#, with: "<br>", options: .regularExpression)
        return "| \(escaped) |"
    }
}

/// Parse the template before substituting anything. A filename containing
/// braces stays literal, and a placeholder can only read a known attribute.
struct CopyTemplate {
    enum Field {
        case size, modified, type
        case format(CopyAsFormat)

        static let choices: [(key: String, field: Field)] = [
            ("name", .format(.name)), ("stem", .format(.stem)), ("size", .size),
            ("modified", .modified), ("type", .type), ("path", .format(.path)),
            ("relativePath", .format(.relativePath)), ("parent", .format(.parent)),
            ("fileURL", .format(.fileURL)), ("shell", .format(.shell)),
            ("markdown", .format(.markdown)), ("image", .format(.image))
        ]

        var title: String {
            switch self {
            case .size: "大小"
            case .modified: "修改时间"
            case .type: "类型"
            case .format(let format): format.rawValue
            }
        }

        func values(in selection: CopyAsSelection) -> [String]? {
            switch self {
            case .size: selection.items.map(\.sizeLabel)
            case .modified: selection.items.map(\.modifiedLabel)
            case .type: selection.items.map(\.typeLabel)
            case .format(let format): selection.values(format)
            }
        }
    }

    enum Problem: LocalizedError {
        case empty
        case unmatched
        case unknown(String)

        var errorDescription: String? {
            switch self {
            case .empty: "请输入每项的格式。"
            case .unmatched: "请用 {{ 和 }} 包住占位符。"
            case .unknown(let key): "未知占位符：{{\(key)}}"
            }
        }
    }

    private enum Part {
        case literal(String)
        case field(Field)
    }
    private var parts: [Part] = []

    init(_ template: String) throws {
        guard !template.isEmpty else { throw Problem.empty }
        var remaining = template[...]
        while let open = remaining.range(of: #"\{\{|\}\}"#, options: .regularExpression) {
            guard remaining[open] == "{{" else { throw Problem.unmatched }
            parts.append(.literal(String(remaining[..<open.lowerBound])))
            remaining = remaining[open.upperBound...]
            guard let close = remaining.range(of: "}}") else { throw Problem.unmatched }
            let key = String(remaining[..<close.lowerBound])
            guard let field = Field.choices.first(where: { $0.key == key })?.field else {
                throw Problem.unknown(key)
            }
            parts.append(.field(field))
            remaining = remaining[close.upperBound...]
        }
        parts.append(.literal(String(remaining)))
    }

    func supports(_ selection: CopyAsSelection) -> Bool {
        for case .field(.format(let format)) in parts where !selection.supports(format) { return false }
        return true
    }

    func rows(in selection: CopyAsSelection) -> [String]? {
        var rows = Array(repeating: "", count: selection.items.count)
        for part in parts {
            switch part {
            case .literal(let text):
                for index in rows.indices { rows[index] += text }
            case .field(let field):
                guard let values = field.values(in: selection) else { return nil }
                for index in rows.indices { rows[index] += values[index] }
            }
        }
        return rows
    }
}
