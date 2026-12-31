import Foundation

/// Snapshot only on explicit opt-in. Name corrections never reread the pasteboard.
struct ClipboardFile: Equatable {
    enum TextKind { case plain, json, markdown, csv, tsv }

    enum Format: String, CaseIterable {
        case text = "txt", markdown = "md", json, csv, webloc, png

        var title: String {
            switch self {
            case .text: "纯文本（.txt）"
            case .markdown: "Markdown（.md）"
            case .json: "JSON（.json）"
            case .csv: "CSV 表格（.csv）"
            case .webloc: "网页链接（.webloc）"
            case .png: "PNG 图片（.png）"
            }
        }

        var name: String {
            switch self {
            case .text: "文本"
            case .markdown: "笔记"
            case .json: "数据"
            case .csv: "表格"
            case .webloc: "网页链接"
            case .png: "截图"
            }
        }
    }

    private let contents: [Format: Data]
    private(set) var format: Format
    let suggestedName: String
    let linkAddress: String?
    var formats: [Format] { Format.allCases.filter { contents[$0] != nil } }
    var bytes: Data { contents[format]! }

    init(text: String?, png: Data?, webURL: String? = nil, kind: TextKind = .plain) throws {
        let limit = FileActionPlan.initialContentLimit
        var choices: [Format: Data] = [:]
        var suggestion: Format = .text
        var name: String?
        var address: String?
        if let text, !text.isEmpty, text.utf8.count <= limit {
            let data = Data(text.utf8)
            choices[.text] = data
            choices[.markdown] = data
            if kind == .plain, let link = Self.webLink(webURL ?? text), link.data.count <= limit {
                choices[.webloc] = link.data
                suggestion = .webloc
                name = link.host
                address = link.address
            } else if kind == .plain || kind == .json, Self.isJSON(data) {
                choices[.json] = data
                suggestion = .json
            } else if let csv = ClipboardTable.csv(from: data, kind: kind), csv.count <= limit {
                choices[.csv] = csv
                suggestion = .csv
            } else if kind == .plain || kind == .markdown,
                      let title = Self.markdownTitle(in: text, declared: kind == .markdown) {
                suggestion = .markdown
                name = title
            }
        }
        if let png, !png.isEmpty, png.count <= limit {
            choices[.png] = png
            if suggestion == .text { suggestion = .png }
        }
        guard !choices.isEmpty else {
            if text?.isEmpty != false && png?.isEmpty != false {
                throw ActionFailure.rejected("请先复制文本、网页链接或图片。")
            }
            throw ActionFailure.rejected("剪贴板内容超过 4 MB，请复制较小的文本或图片。")
        }
        linkAddress = address
        contents = choices
        format = suggestion
        suggestedName = Self.safeName(name, format: suggestion)
    }

    mutating func select(_ choice: Format) {
        if contents[choice] != nil { format = choice }
    }

    private static func isJSON(_ data: Data) -> Bool {
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else { return false }
        // Foundation accepts trailing commas. Ignore comma-like text inside strings.
        var quoted = false
        var escaped = false
        var comma = false
        for byte in data {
            if quoted {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { quoted = false }
            } else if byte > 32 {
                if comma && (byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}")) { return false }
                comma = byte == UInt8(ascii: ",")
                quoted = byte == UInt8(ascii: "\"")
            }
        }
        return true
    }

    private static func webLink(_ text: String) -> (host: String, address: String, data: Data)? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= FileActionPlan.initialContentLimit, value.prefix(4).lowercased() == "http",
              !value.contains(where: \.isWhitespace), !value.contains("\\"),
              let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
              !host.contains(where: \.isWhitespace), !host.contains("/"), host != ".",
              url.port.map({ (1...65535).contains($0) }) ?? true,
              let data = try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString],
                                                              format: .xml, options: 0) else { return nil }
        return (host, url.absoluteString, data)
    }

    /// Inspect a bounded sample for Markdown markers. An empty title uses the dated fallback.
    private static func markdownTitle(in text: String, declared: Bool) -> String? {
        let sample = String(decoding: text.utf8.prefix(8192), as: UTF8.self)
        let heading = #"(?m)^ {0,3}#{1,6}[ \t]+\S[^\r\n]*"#
        if let range = sample.range(of: heading, options: .regularExpression) {
            return sample[range].trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "#")))
        }
        let block = #"(?m)^ {0,3}(?:[\-*+>][ \t]+\S|\d{1,9}[.)][ \t]+\S|```|~~~|\|? *:?-{3,}:? *\|)"#
        let inline = #"\[[^\]\r\n]+\]\([^)\r\n]+\)|\*\*[^*\r\n]+\*\*|__[^_\r\n]+__|`[^`\r\n]+`"#
        return declared || sample.range(of: block + "|" + inline, options: .regularExpression) != nil ? "" : nil
    }

    private static func safeName(_ value: String?, format: Format) -> String {
        if let value {
            let excluded = CharacterSet.controlCharacters.union(.illegalCharacters)
                .union(CharacterSet(charactersIn: "/:\\"))
            let cleaned = value.components(separatedBy: excluded).joined(separator: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            let name = String(cleaned.prefix(48))
            if !name.isEmpty, name.utf8.count <= 200 { return name }
        }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(format.name) \(stamp.string(from: Date()))"
    }
}
