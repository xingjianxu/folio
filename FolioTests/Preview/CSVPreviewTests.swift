import Foundation
import Testing
@testable import Folio

struct CSVPreviewTests {
    private func parse(_ source: String, truncated: Bool = false, name: String = "Test.csv") throws -> CSVPreview {
        try CSVPreview(PreviewText(bytes: Data(source.utf8), truncated: truncated, name: name))
    }

    @Test func quotesEscapesAndRecordTerminatorsPreserveFieldContents() throws {
        let input = "\u{feff}Name,Note,Value\r\n\"A, B\",\"a\r\nb\rc\nd\"\"!\",=SUM(A1:A3)\n,  ,\r\"\""
        let table = try parse(input)
        #expect(table.records.map(\.fields) == [
            ["Name", "Note", "Value"], ["A, B", "a\r\nb\rc\nd\"!", "=SUM(A1:A3)"], ["", "  ", ""], [""]
        ])
        #expect(try parse("\n\r\n,").records.map(\.fields) == [[""], [""], ["", ""]])
        #expect(try parse("").records.isEmpty)
        #expect(try parse(",\u{301}a,").records.first?.fields == ["", "\u{301}a", ""])
        #expect(try parse("a,b\t\"c\td\"\n", name: "File.TSV").records.first?.fields == ["a,b", "c\td"])
    }

    @Test func sortIsStableAndFiltersDoNotChangeRecordsOrEvaluateFormulas() throws {
        let table = try parse("Name,Name\nfirst,10,=1+2\nsecond,2\nthird\nfourth,2,@SUM\nfifth,,+1")
        #expect(table.columnCount == 3)
        #expect(table.records[3][2] == "")
        #expect(table.records[1][2] == "=1+2")
        let up = CSVPreview.Sort(column: 1)
        let down = CSVPreview.Sort(column: 1, ascending: false)
        #expect(table.rows(header: true, query: "", sort: up).map(\.id) == [3, 5, 2, 4, 1])
        #expect(table.rows(header: true, query: "", sort: down).map(\.id) == [1, 2, 4, 3, 5])
        #expect(table.rows(header: true, query: "IR", sort: up).map(\.id) == [3, 1])
        #expect(table.rows(header: true, query: "+", sort: nil).map(\.id) == [1, 5])
        #expect(table.rows(header: true, query: "Name", sort: nil).isEmpty)
        #expect(table.rows(header: false, query: "", sort: nil).map(\.id) == [0, 1, 2, 3, 4, 5])
    }

    @Test func malformedInputAndTruncatedRecordsAreDistinct() throws {
        for input in ["\"unclosed", "a\"b", "\"field\"b"] {
            #expect(throws: CSVPreview.Failure.quotes) { try parse(input) }
        }
        let invalid = PreviewText(bytes: Data([0xff, 0x00]), truncated: false, name: "File.csv")
        #expect(throws: CSVPreview.Failure.encoding) { try CSVPreview(invalid) }
        #expect(throws: CSVPreview.Failure.incomplete) { try parse("\"a\nb", truncated: true) }
        for tail in ["", "a", "a,", "\"a\"", "\"a\nb", "a,\"b\r\n"] {
            let preview = try parse("first\r\n" + tail, truncated: true)
            #expect(preview.records.map(\.fields) == [["first"]])
            #expect(preview.clippedRows)
        }
    }

    @Test func tallAndWideInputsHaveExplicitLimits() throws {
        let full = String(repeating: "x\r\n", count: CSVPreview.recordLimit)
        #expect(try !parse(full).clippedRows)
        let tall = try parse(full + "y")
        #expect(tall.clippedRows)
        #expect(tall.records.count == CSVPreview.recordLimit)
        let wide = try parse(String(repeating: ",", count: 32000) + "\nnext,line")
        #expect(wide.clippedColumns)
        #expect(wide.columnCount == CSVPreview.columnLimit)
        #expect(wide.records.last?.fields == ["next", "line"])
    }

    @MainActor @Test func authorizedGalleryAndPaneReadOnlyCompleteRowsInWindow() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Large.csv"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Large.csv" })
            let file = root.appending(path: item.name)
            let source = "Title,Notes\nCity,\"A, B\"\nLong,\"" + String(repeating: "中\n", count: 25000) + "\""
            let bytes = Data(source.utf8)
            try bytes.write(to: file)
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            for input in [item, nil] {
                guard case .text(.csv, let text) = try await request.load(item: input, localFiles: localFiles) else {
                    Issue.record("Expected CSV preview")
                    return
                }
                #expect(localFiles.context.localReads.isEmpty)
                #expect(text.bytes == bytes.prefix(PreviewText.limit))
                #expect(text.truncated)
                let table = try CSVPreview(text)
                #expect(table.records.map(\.fields) == [["Title", "Notes"], ["City", "A, B"]])
            }
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}
