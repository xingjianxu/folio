import Foundation

/// Validate the complete table. Preview row/column limits must never truncate a saved file.
enum ClipboardTable {
    private static let tab = UInt8(ascii: "\t")
    private static let comma = UInt8(ascii: ",")
    private static let quote = UInt8(ascii: "\"")
    private static let cr = UInt8(ascii: "\r")
    private static let lf = UInt8(ascii: "\n")

    static func csv(from data: Data, kind: ClipboardFile.TextKind) -> Data? {
        switch kind {
        case .json, .markdown: return nil
        case .csv: return parse(data, tabSeparated: false)
        case .tsv: return parse(data, tabSeparated: true)
        case .plain:
            if data.contains(tab), let converted = parse(data, tabSeparated: true) { return converted }
            // A single comma in ordinary prose is insufficient evidence of CSV.
            guard data.contains(comma), data.contains(lf) || data.contains(cr) else { return nil }
            return parse(data, tabSeparated: false, minimumRows: 2)
        }
    }

    /// Keep quoted fields (including embedded line breaks) and existing CSV byte-for-byte.
    /// Only TSV needs new delimiters and quoting for bare fields containing commas or quotes.
    private static func parse(_ data: Data, tabSeparated: Bool, minimumRows: Int = 1) -> Data? {
        let delimiter = tabSeparated ? tab : comma
        var output = Data()
        var width: Int?
        var columns = 0
        var rows = 0
        var index = data.startIndex
        while true {
            let start = index
            var escape = false
            if index < data.endIndex, data[index] == quote {
                index += 1
                while true {
                    guard index < data.endIndex else { return nil }
                    let byte = data[index]
                    index += 1
                    if byte == quote {
                        guard index < data.endIndex, data[index] == quote else { break }
                        index += 1
                    }
                }
            } else {
                while index < data.endIndex {
                    let byte = data[index]
                    if byte == delimiter || byte == lf || byte == cr { break }
                    if byte == quote && !tabSeparated { return nil }
                    if byte == quote || byte == comma { escape = true }
                    index += 1
                }
            }
            if tabSeparated {
                if escape {
                    output.append(quote)
                    for byte in data[start..<index] {
                        if byte == quote { output.append(quote) }
                        output.append(byte)
                    }
                    output.append(quote)
                } else {
                    output.append(data[start..<index])
                }
            }
            columns += 1
            if index < data.endIndex, data[index] == delimiter {
                if tabSeparated { output.append(comma) }
                index += 1
                continue
            }
            guard columns > 1, width == nil || width == columns else { return nil }
            width = columns
            columns = 0
            rows += 1
            if index == data.endIndex { break }
            let newline = data[index]
            guard newline == lf || newline == cr else { return nil }
            if tabSeparated { output.append(newline) }
            index += 1
            if newline == cr, index < data.endIndex, data[index] == lf {
                if tabSeparated { output.append(lf) }
                index += 1
            }
            if index == data.endIndex { break }
        }
        if tabSeparated { return output }
        return rows >= minimumRows ? data : nil
    }
}
