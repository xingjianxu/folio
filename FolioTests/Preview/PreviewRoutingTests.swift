#if os(macOS)
import Foundation
import Testing
@testable import Folio

@MainActor
struct PreviewRoutingTests {
    @Test func builtInTypesAreIndependentOfCaseAndDirectoryNames() {
        let examples: [String: PreviewFormat] = [
            "Photo.PNG": .image, "Sample.dng": .image, "Song.m4a": .audio, "Video.mp4": .video,
            "File.PDF": .pdf, "Notes.docx": .office, "File.swift": .source, "Doc.MD": .markup,
            "Data.json": .structured, "Index.csv": .csv, "Type.otf": .font, "Shape.usdz": .model,
            "Store.sqlite": .sqlite, "File.zip": .archive, "File.bin": .binary, "README": .unknown
        ]
        for (name, format) in examples {
            #expect(PreviewFormat(BrowserItem(id: name, name: name, kind: .file)) == format)
            #expect(PreviewFormat(BrowserItem(id: name, name: name, kind: .directory)) == .directory)
        }
    }

    @Test func galleryAndRestoredTextUseBoundedReadsAndReleaseDescriptors() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Read.md"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Read.md" })
            let reference = try SavedResource(#require(item.resource))
            let file = root.appending(path: item.name)
            let prefix = String(repeating: "a", count: PreviewText.limit - 1)
            let bytes = Data((prefix + "中文").utf8)
            try bytes.write(to: file)
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            for input in [item, nil] {
                guard case .text(.markup, let text) = try await request.load(item: input, localFiles: localFiles) else {
                    Issue.record("Expected plain, read-only Markdown")
                    return
                }
                #expect(text.truncated)
                #expect(text.value == prefix)
                #expect(localFiles.context.localReads.isEmpty)
            }
            #expect(try Data(contentsOf: file) == bytes)
            try Data([0, 0xff]).write(to: file)
            guard case .text(.markup, let invalid) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Invalid UTF-8 must keep the original bytes for binary and encoding options")
                return
            }
            #expect(invalid.value == nil)
            #expect(invalid.bytes == Data([0, 0xff]))
            #expect(localFiles.context.localReads.isEmpty)
        }
    }

    @Test func directoryUsesVersionedPagesAndRespectsManualSizePolicy() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first)
            let folder = root.appending(path: item.name)
            let nested = folder.appending(path: "Nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            for n in 0...DirectoryWindow.size {
                try Data([1]).write(to: folder.appending(path: "\(n).txt"))
            }
            try Data([1, 2, 3]).write(to: nested.appending(path: "Other.csv"))
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            guard case .directory(let summary) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Expected directory summary")
                return
            }
            #expect(summary.total == DirectoryWindow.size + 2)
            #expect(summary.counts == ["TXT": DirectoryWindow.size + 1, "文件夹": 1])
            #expect(try await summary.measure(reference, using: localFiles, policy: .manual, refresh: false) == .unmeasured)
            let size = try await summary.measure(reference, using: localFiles, policy: .manual, refresh: true)
            guard case .measured(let totals) = size else { Issue.record("Missing directory totals"); return }
            #expect(totals.fileCount == DirectoryWindow.size + 2)
            #expect(totals.directoryCount == 1)
            #expect(totals.logicalBytes == DirectoryWindow.size + 4)
            #expect(totals.allocatedBytes > 0)
            try FileManager.default.moveItem(at: folder, to: root.appending(path: "Moved"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            await #expect(throws: DirectoryFailure.self) { try await request.load(item: item, localFiles: localFiles) }
        }
    }

    private final class Handler: SystemFileOpening {
        var opened: [URL] = []
        var picker: () -> URL? = { nil }
        func chooseApplication() async -> URL? { picker() }
        func open(_ url: URL, with application: URL?) async throws -> URL? {
            opened.append(url)
            return application
        }
    }

    @Test func systemFallbackRevalidatesPinnedUnknownFileAfterApplicationPicker() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.folio-unknown", "B.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "A.folio-unknown" })
            let reference = try SavedResource(#require(item.resource))
            let file = root.appending(path: item.name)
            let request = PreviewRequest(reference: reference, revision: nil, localFiles: localFiles)
            guard case .quickLook(.unknown, let url) = try await request.load(item: nil, localFiles: localFiles) else {
                Issue.record("Missing Quick Look fallback")
                return
            }
            #expect(url == file)
            let other = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.select([other.id])
            let handler = Handler()
            try await reference.openPreview(using: localFiles, handler: handler, chooseApplication: false)
            handler.picker = {
                do {
                    try FileManager.default.moveItem(at: file, to: root.appending(path: "Moved"))
                    try Data("Replacement".utf8).write(to: file)
                } catch { Issue.record(error) }
                return root.appending(path: "Reader.app")
            }
            await #expect(throws: ActionFailure.self) {
                try await reference.openPreview(using: localFiles, handler: handler, chooseApplication: true)
            }
            #expect(handler.opened == [file])
            #expect(browser.focusedID == other.id)
        }
    }

    @Test func lateCompletionCannotOverwriteNewerSelectionOrRefresh() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let requests = try browser.visibleItems.filter { $0.kind == .file }.map { item in
                PreviewRequest(reference: try SavedResource(#require(item.resource)), revision: item.resource,
                               localFiles: browser.localFiles)
            }
            let loader = PreviewLoader()
            let (started, start) = AsyncStream<Void>.makeStream()
            let (release, finish) = AsyncStream<Void>.makeStream()
            let old = Task {
                await loader.load(requests[0]) {
                    start.finish()
                    for await _ in release {}
                    throw DirectoryFailure(.stale)
                }
            }
            for await _ in started {}
            #expect(loader.content(for: requests[0]) == nil)
            let latest = PreviewText(bytes: Data("New".utf8), truncated: false, name: "New.txt")
            await loader.load(requests[1]) { .text(.source, latest) }
            #expect(loader.content(for: requests[0]) == nil)
            await loader.load(requests[0]) { .text(.source, latest) }
            finish.finish()
            await old.value
            guard case .text(_, let text) = loader.content(for: requests[0]) else {
                Issue.record("An old failure replaced the current item")
                return
            }
            #expect(text == latest)
            await loader.load(requests[1]) { throw DirectoryFailure(.accessDenied) }
            guard case .failed = loader.content(for: requests[1]) else {
                Issue.record("A current failure was ignored")
                return
            }
        }
    }
}
#endif
