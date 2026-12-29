#if os(macOS)
import Foundation
import Testing
@testable import Folio

@MainActor
struct BinaryPreviewTests {
    private func withPreview(_ bytes: Data,
                             check: @MainActor (BinaryPreview, URL) async throws -> Void) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Sample.BIN"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Sample.BIN" })
            let file = root.appending(path: item.name)
            try bytes.write(to: file)
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            for input in [item, nil] {
                guard case .binary = try await request.load(item: input, localFiles: localFiles) else {
                    Issue.record("Missing binary renderer")
                    return
                }
            }
            try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                try await check(BinaryPreview(read: read), file)
            }
            #expect(localFiles.context.localReads.isEmpty)
        }
    }

    @Test func crossBlockStringsAndByteOffsets() async throws {
        let block = BinaryPreview.blockSize
        var bytes = Data(repeating: 0, count: Int(block) - 2)
        bytes.append(Data("Folio".utf8))
        bytes.append(Data(repeating: 0, count: Int(block) - 4))
        bytes.append(Data("中文🧭Folio".utf8))
        let original = bytes
        try await withPreview(bytes) { preview, file in
            let strings = try await preview.strings(from: 0)
            #expect(strings.items.map(\.text) == ["Folio", "Folio"])
            #expect(strings.items.map(\.id) == [block - 2, block * 2 + 9])
            #expect(strings.next == nil)
            let first = try #require(try await preview.find("Folio", from: 0))
            #expect(first == strings.items[0].range)
            #expect(try await preview.locate(strings.items[0]) == first)
            let changed = BinaryPreview.Extract(id: first.lowerBound, text: "Other", length: 5)
            await #expect(throws: DirectoryFailure.self) { try await preview.locate(changed) }
            let second = try await preview.find("Folio", from: first.lowerBound + 1)
            #expect(second == strings.items[1].range)
            let unicode = try await preview.find("中文🧭", from: 0)
            #expect(unicode == (block * 2 - 1)..<(block * 2 + 9))
            #expect(try await preview.find("folio", from: 0) == nil)
            #expect(try await preview.find("", from: 0) == nil)
            let page = try await preview.page(containing: first.lowerBound)
            #expect(page.number == 64)
            #expect(page.rows.last?.characters == "......Fo")
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func boundedPagesPrintableRangeAndTail() async throws {
        var bytes = Data(repeating: 0xff, count: Int(BinaryPreview.pageSize))
        bytes.append(contentsOf: [0x1F, 0x20, 0x21, 0x7E, 0x7F, 0x00, 0xE2, 0x41, 0x42])
        try await withPreview(bytes) { preview, _ in
            let first = try await preview.page(containing: 0)
            #expect(first.count == 2)
            #expect(first.rows.count == 128)
            #expect(first.rows.last?.line == "000003F8  FF FF FF FF FF FF FF FF  ........")
            let last = try await preview.page(containing: first.size - 1)
            #expect(last.number == 2)
            #expect(last.rows.count == 2)
            #expect(last.rows[0].characters == ". !~...A")
            #expect(last.rows[1].id == 1032)
            #expect(last.rows[1].hex == "42")
            #expect(last.rows[1].characters == "B")
            #expect(BinaryPreview.address(0x1_0000_0001) == "100000001")
            await #expect(throws: DirectoryFailure.self) { try await preview.page(containing: first.size) }
        }
    }

    @Test func emptyFile() async throws {
        try await withPreview(Data()) { preview, _ in
            let page = try await preview.page(containing: 0)
            #expect(page.rows.isEmpty)
            #expect(page.count == 0)
            #expect(try await preview.strings(from: 0).items.isEmpty)
            #expect(try await preview.find("Folio", from: 0) == nil)
        }
    }

    @Test func stringBatchesResumeAfterDelimiterAndBoundHugeRuns() async throws {
        let length = BinaryPreview.blockSize * 2 + 3
        var bytes = Data(repeating: 0x41, count: Int(length))
        bytes.append(Data(String(repeating: "\0test", count: 63).utf8))
        bytes.append(Data("\0abc\0tail".utf8))
        try await withPreview(bytes) { preview, _ in
            let batch = try await preview.strings(from: 0)
            #expect(batch.items.count == 64)
            #expect(batch.items.first?.text.utf8.count == 128)
            #expect(batch.items.first?.clipped == true)
            #expect(batch.items.first?.range == 0..<length)
            let next = try #require(batch.next)
            let last = try await preview.strings(from: next)
            #expect(last.items == [BinaryPreview.Extract(id: next + 4, text: "tail", length: 4)])
            #expect(last.next == nil)
        }
    }

    @Test func readFailsAfterTruncation() async throws {
        try await withPreview(Data(repeating: 1, count: 2064)) { preview, file in
            _ = try await preview.page(containing: 0)
            try Data().write(to: file)
            await #expect(throws: POSIXError.self) { try await preview.page(containing: 1024) }
        }
    }
}
#endif
