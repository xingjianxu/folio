import Foundation

/// Only complete records from the authorized read window participate in sort and filter.
struct CSVPreview: Sendable {
    static let recordLimit = 4096
    static let columnLimit = 64

    enum Failure: String, Error {
        case encoding = "无法解码，请在源码视图切换编码"
        case quotes = "字段引号不匹配，请检查源码"
        case incomplete = "前 64 KiB 中没有完整记录"
    }

    struct Record: Identifiable, Sendable {
        let id: Int
        let fields: [String]

        subscript(column: Int) -> String {
            fields.indices.contains(column) ? fields[column] : ""
        }
    }

    struct Sort: Equatable, Sendable {
        let column: Int
        var ascending = true
    }

    let records: [Record]
    let columnCount: Int
    let clippedRows: Bool
    let clippedColumns: Bool

    init(_ text: PreviewText) throws(Failure) {
        guard let source = text.value else { throw Failure.encoding }
        let separator: Unicode.Scalar = text.name.lowercased().hasSuffix(".tsv") ? "\t" : ","
        enum State { case start, bare, quoted, afterQuote }
        var state = State.start
        var records: [Record] = []
        var fields: [String] = []
        var field = ""
        var clippedRows = text.truncated
        var clippedColumns = false
        var afterCR = false

        func finishField() {
            if fields.count < Self.columnLimit {
                fields.append(field)
            } else {
                clippedColumns = true
            }
            field = ""
            state = .start
        }

        func finishRecord() {
            finishField()
            records.append(Record(id: records.count, fields: fields))
            fields = []
        }

        // Scalar scanning keeps delimiters distinct from adjacent combining
        // marks and preserves the exact CR/LF sequence inside a quoted field.
        for scalar in source.unicodeScalars {
            if afterCR {
                afterCR = false
                if scalar == "\n" { continue }
            }
            guard records.count < Self.recordLimit else {
                clippedRows = true
                break
            }
            if scalar == "\"" {
                switch state {
                case .start: state = .quoted
                case .bare: throw .quotes
                case .quoted: state = .afterQuote
                case .afterQuote:
                    field.append("\"")
                    state = .quoted
                }
            } else if state == .quoted {
                field.unicodeScalars.append(scalar)
            } else if scalar == separator {
                finishField()
            } else if scalar == "\r" || scalar == "\n" {
                finishRecord()
                afterCR = scalar == "\r"
            } else {
                guard state != .afterQuote else { throw .quotes }
                field.unicodeScalars.append(scalar)
                state = .bare
            }
        }
        if !clippedRows {
            guard state != .quoted else { throw .quotes }
            if state != .start || !fields.isEmpty { finishRecord() }
        }
        if records.isEmpty && text.truncated { throw .incomplete }
        self.records = records
        columnCount = records.map(\.fields.count).max() ?? 0
        self.clippedRows = clippedRows
        self.clippedColumns = clippedColumns
    }

    func rows(header: Bool, query: String, sort: Sort?) -> [Record] {
        var rows = records.dropFirst(header ? 1 : 0).filter { row in
            query.isEmpty || row.fields.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        if let sort {
            rows.sort {
                $0[sort.column].localizedStandardCompare($1[sort.column])
                    == (sort.ascending ? .orderedAscending : .orderedDescending)
            }
        }
        return rows
    }
}
