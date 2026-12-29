#if os(macOS)
import Foundation
import Testing
@testable import Folio

@Suite(.timeLimit(.minutes(1)))
struct TextEditorTests {
    @Test(arguments: SourceEncoding.allCases)
    func preservesEncodingBOMMixedBreaksAndFinalNewline(encoding: SourceEncoding) async throws {
        let original = encoding == .latin1 ? "Café" : "中文🧭"
        for bom in [Data(), Data(encoding.byteOrderMark)] {
            for ending in ["\r\n", "\r", "\n"] {
                let text = original + ending + "two\rthree\nfour\r\n"
                let bytes = bom + (try #require(text.data(using: encoding.encoding)))
                let source = try await TextEditSource.open(bytes, encoding: encoding)
                #expect(source.hasBOM == !bom.isEmpty)
                #expect(source.newline == ending)
                #expect(source.text == text)
                #expect(try await source.encode(text) == bytes)
                let tail = try #require("last".data(using: encoding.encoding))
                #expect(try await source.encode(text + "last") == bytes + tail)
            }
        }
    }

    @Test func rejectsInvalidDataWrongBOMAndLossyConversions() async throws {
        for bytes in [Data([0x41, 0x00]), Data([0xff]), Data([0xEF, 0xBB, 0xBF, 0xF0])] {
            await #expect(throws: ActionFailure.self) { try await TextEditSource.open(bytes, encoding: .utf8) }
        }
        let latin = try await TextEditSource.open(Data([0xE9]), encoding: .latin1)
        await #expect(throws: ActionFailure.self) { try await latin.encode("中文") }
        await #expect(throws: ActionFailure.self) {
            try await TextEditSource.open(Data([0xef, 0xbb, 0xbf, 0x41]), encoding: .latin1)
        }
        let empty = try await TextEditSource.open(Data(), encoding: .utf8)
        #expect(empty.newline == "\n")
        #expect(try await empty.encode("").isEmpty)
        await #expect(throws: ActionFailure.self) { try await empty.encode("A\u{0}B") }
    }

    @MainActor @Test func fullFileBeyondPreviewCapReopensWithSelectedEncoding() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["notes.txt"]) { browser, root in
            let file = root.appending(path: "notes.txt")
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "notes.txt" })
            let reference = try SavedResource(#require(item.resource))
            let original = "Café\r\n" + String(repeating: "line\r\n", count: 12_000) + "last"
            let bytes = try #require(original.data(using: .isoLatin1))
            try bytes.write(to: file)
            let request = PreviewRequest(reference: reference, revision: nil, localFiles: localFiles)
            guard case let .text(.source, preview) = try await request.load(item: nil, localFiles: localFiles) else {
                Issue.record("Missing source preview")
                return
            }
            #expect(preview.value == nil && preview.truncated)
            let target = try #require(TextEditDocument.editableItem(preview))
            let document = try await TextEditDocument.begin(target, using: localFiles, encoding: .latin1)
            #expect(!document.changed && document.draft == original)
            document.draft += " 🧭"
            await #expect(throws: ActionFailure.self) { try await document.save(in: browser) }
            #expect(document.changed && document.draft.hasSuffix(" 🧭"))
            #expect(try Data(contentsOf: file) == bytes)
            document.draft = original + " été"
            browser.select([target.id])
            _ = try await document.save(in: browser)
            #expect(!document.changed && !document.saving)
            #expect(try Data(contentsOf: file) == bytes + Data([32, 0xE9, 0x74, 0xE9]))
            await browser.loadPending()
            let saved = try #require(browser.selectedItems.first)
            let reopened = try await TextEditDocument.begin(saved, using: localFiles, encoding: .latin1)
            #expect(reopened.draft == original + " été")
            #expect(localFiles.context.localReads.isEmpty)
        }
    }

    @MainActor @Test func rejectsReadOnlyStaleAndInvalidBytesOutsidePreview() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["test.swift"]) { browser, root in
            let file = root.appending(path: "test.swift")
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "test.swift" })
            var bytes = Data(repeating: 65, count: PreviewText.limit)
            bytes.append(0xff)
            try bytes.write(to: file)
            await #expect(throws: ActionFailure.self) {
                try await TextEditDocument.begin(item, using: localFiles, encoding: .utf8)
            }
            try Data("é".utf8).write(to: file)
            let document = try await TextEditDocument.begin(item, using: localFiles, encoding: .utf8)
            document.draft = "e\u{301}"
            #expect(document.changed)
            let external = Data("external".utf8)
            try external.write(to: file)
            await #expect(throws: ActionFailure.self) { try await document.save(in: browser) }
            #expect(document.changed && !document.saving)
            #expect(document.draft.utf8.elementsEqual("e\u{301}".utf8))
            #expect(try Data(contentsOf: file) == external)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
            await #expect(throws: ActionFailure.self) {
                try await TextEditDocument.begin(item, using: localFiles, encoding: .utf8)
            }
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: nil, localFiles: localFiles)
            guard case let .text(_, preview) = try await request.load(item: nil, localFiles: localFiles) else {
                Issue.record("Read-only files should still preview")
                return
            }
            #expect(TextEditDocument.editableItem(preview) == nil)
        }
    }
}
#endif
