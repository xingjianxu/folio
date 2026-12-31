import AppKit
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QuickZIPTests {
    @Test func windowsNamesAreUniqueWithinEachParent() {
        var names = WindowsZIPNames()
        #expect(names.allocate("CON.txt") == "_CON.txt")
        #expect(names.allocate("CON.\u{301}a") == "_CON.\u{301}a")
        #expect(names.allocate("folder/\u{301}a.txt") == "folder/\u{301}a.txt")
        #expect(names.allocate("lpt¹.tar.gz") == "_lpt¹.tar.gz")
        #expect(names.allocate("a:b?.txt") == "a_b_.txt")
        #expect(names.allocate("A\\B*.TXT") == "A_B_ 2.TXT")
        #expect(names.allocate("A_B_ 2.txt") == "A_B_ 2 2.txt")
        #expect(names.allocate("... ") == "_")
        #expect(names.allocate("资料/a_b_.txt") == "资料/a_b_.txt")
        #expect(names.allocate("资料/a\u{1}b_.txt. ") == "资料/a_b_ 2.txt")
        #expect(names.allocate("资料/照片😀.jpg") == "资料/照片😀.jpg")
        let long = WindowsZIPNames.numbered(String(repeating: "文", count: 254) + ".zip", 22)
        #expect(long.utf16.count == 255 && long.hasSuffix(" 22.zip"))
    }

    @Test func folderZIPFiltersOnlyMetadataAndPreservesData() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let input = root.appending(path: "subfolder")
            let files = FileManager.default
            for folder in ["空目录", "__MACOSX", "目录?"] {
                try files.createDirectory(at: input.appending(path: folder), withIntermediateDirectories: false)
            }
            let content = Data(String(repeating: "中文 😀", count: 256).utf8)
            try content.write(to: input.appending(path: "目录?/报告.txt"))
            for name in [".DS_Store", "__MACOSX/extra", ".gitignore", "._source", "aux.txt", "a*.txt", "A?.txt"] {
                try Data(name.utf8).write(to: input.appending(path: name))
            }
            try Data([0, 5, 0x16, 7, 0, 2, 0, 0]).write(to: input.appending(path: "._aux.txt"))
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let quick = QuickZIP(downloads: root, board: board)
            await quick.start(browser.visibleItems, in: browser).value
            try #require(browser.archiveError == nil)
            #expect(browser.archiveNotice?.contains("Windows") == true)
            let zip = root.appending(path: "subfolder.zip")
            let reader = try ArchiveReader(zip)
            var paths = Set<String>()
            var collisions = Set<Data>()
            while let entry = try reader.next() {
                #expect(!entry.locked)
                paths.insert(entry.path)
                if entry.path.uppercased().hasPrefix("SUBFOLDER/A_") {
                    collisions.insert(try ArchiveReader(zip).read(entry.path, limit: 100))
                }
            }
            #expect(paths.contains("subfolder/空目录"))
            #expect(paths.contains("subfolder/.gitignore") && paths.contains("subfolder/._source"))
            #expect(paths.contains("subfolder/_aux.txt"))
            #expect(paths.count == 9)
            #expect(collisions == [Data("a*.txt".utf8), Data("A?.txt".utf8)])
            #expect(try ArchiveReader(zip).read("subfolder/目录_/报告.txt", limit: 8192) == content)
            #expect(try Data(contentsOf: input.appending(path: "目录?/报告.txt")) == content)
            Attachment.record(try Data(contentsOf: zip), named: "QuickZIP.zip")
        }
    }

    @Test func publishesNumberedFileAndCopiesTheActualOutput() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["报告.pdf", "other"]) { browser, root in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let folder = root.appending(path: "subfolder")
            let original = folder.appending(path: "报告.pdf.zip")
            let saved = folder.appending(path: "报告.pdf 2.zip")
            try Data("keep".utf8).write(to: original)
            let file = try #require(browser.visibleItems.first { $0.name == "报告.pdf" })
            let bytes = Data(repeating: 65, count: 8192)
            try bytes.write(to: root.appending(path: file.name))
            let other = try #require(browser.visibleItems.first { $0.name == "other" })
            browser.select([other.id])
            let before = browser.currentLocation
            let quick = QuickZIP(downloads: folder, board: board)
            await quick.start([file], in: browser).value
            try #require(browser.archiveError == nil)
            #expect(browser.currentLocation == before && browser.selectedIDs == [other.id])
            #expect(try Data(contentsOf: original) == Data("keep".utf8))
            let urls = try #require(board.readObjects(forClasses: [NSURL.self]) as? [URL])
            #expect(urls.map(\.path) == [saved.path])
            #expect(board.data(forType: FileClipboard.reference) != nil)
            let archive = try Data(contentsOf: saved)
            let central = try #require(archive.range(of: Data([80, 75, 1, 2]))?.lowerBound)
            #expect(archive[7] & 8 != 0 && archive[central + 9] & 8 != 0)
            #expect(archive[8] == 8 && archive[central + 10] == 8)
            #expect(try ArchiveReader(saved).read(file.name, limit: 8192) == bytes)
            let record = try #require(try await browser.localFiles?.actions.history().first)
            #expect(record.targets[0] == LocalFiles.path(of: saved))
        }
    }

    @Test func newerRequestsAndClipboardChangesWin() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A", "B"]) { browser, root in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let folder = root.appending(path: "subfolder")
            let quick = QuickZIP(downloads: folder, board: board)
            let files = browser.visibleItems.filter { $0.kind == .file }
            let first = quick.start(files, in: browser)
            let second = quick.start(files, in: browser)
            let last = quick.start([files[0]], in: browser)
            await first.value
            await second.value
            await last.value
            try #require(browser.archiveError == nil)
            let urls = try #require(board.readObjects(forClasses: [NSURL.self]) as? [URL])
            #expect(urls.map(\.lastPathComponent) == [files[0].name + ".zip"])
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(names.contains("Archive.zip") && names.contains("Archive 2.zip"))
            let delayed = quick.start([files[1]], in: browser)
            board.clearContents()
            board.setString("newer", forType: .string)
            await delayed.value
            #expect(board.string(forType: .string) == "newer")
            #expect(browser.archiveNotice?.contains("未自动复制") == true)
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: files[1].name + ".zip").path))
        }
    }

    @Test func collectionAndRecentWindowsKeepTheirOwnNoticesAndShareOneClipboard() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["CON.txt", "Brief.pdf"]) { collection, root in
            let files = try #require(collection.localFiles)
            let resource = try #require(collection.visibleItems.first { $0.name == "CON.txt" }?.resource)
            let id = try await files.collections.create(name: "Shared")
            try await files.collections.add([SavedResource(resource)], to: id)
            try #require(collection.openCollection(id: id))
            await collection.loadPending()
            let recent = BrowserState(client: files)
            let opened = RecentFile(url: root.appending(path: "Brief.pdf"), opened: .now)
            files.context.recentFiles = RecentFiles { SpotlightRecentFiles.Results { $0.yield([opened]) } }
            recent.navigate(to: .recentFiles(source: files.context.source))
            await recent.loadPending()
            try #require(collection.visibleItems.map(\.name) == ["CON.txt"])
            try #require(recent.visibleItems.map(\.name) == ["Brief.pdf"])
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let quick = QuickZIP(downloads: root, board: board)
            let first = quick.start(collection.visibleItems, in: collection)
            let last = quick.start(recent.visibleItems, in: recent)
            await first.value
            await last.value
            #expect(collection.currentLocation?.collectionID == id && recent.showsRecentFiles)
            #expect(collection.archiveError == nil && recent.archiveError == nil)
            #expect(collection.archiveNotice?.contains("Windows") == true)
            #expect(collection.archiveNotice?.contains("未自动复制") == true)
            #expect(recent.archiveNotice?.contains("已压缩并复制") == true)
            let urls = try #require(board.readObjects(forClasses: [NSURL.self]) as? [URL])
            #expect(urls.map(\.lastPathComponent) == ["Brief.pdf.zip"])
        }
    }

    @Test func invalidTargetsAndFailedCompressionLeaveNoArtifacts() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["file"]) { browser, root in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("keep", forType: .string)
            let subfolder = root.appending(path: "subfolder")
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            let nested = subfolder.appending(path: "nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            for target in [subfolder, nested, root.appending(path: "file")] {
                browser.archiveError = nil
                await QuickZIP(downloads: target, board: board).start([folder], in: browser).value
                #expect(browser.archiveError != nil)
            }
            let file = try #require(browser.visibleItems.first { $0.kind == .file })
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: nested.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nested.path) }
            browser.archiveError = nil
            await QuickZIP(downloads: nested, board: board).start([file], in: browser).value
            #expect(browser.archiveError?.contains("下载文件夹不可用") == true)
            try FileManager.default.createSymbolicLink(at: subfolder.appending(path: "link"), withDestinationURL: root)
            browser.archiveError = nil
            await QuickZIP(downloads: root, board: board).start([folder], in: browser).value
            #expect(browser.archiveError != nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["file", "subfolder"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: subfolder.path).sorted() == ["link", "nested"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: nested.path).isEmpty)
            #expect(board.string(forType: .string) == "keep")
        }
    }

    @Test func duplicateDescendantsAreVerifiedAndPackedOnce() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let folder = try #require(browser.visibleItems.first)
            let child = root.appending(path: "subfolder/document")
            try Data("original".utf8).write(to: child)
            let source = try #require(browser.localFiles?.context.source)
            let original = try LocalFiles.resource(at: child, source: source)
            let row = LocalDirectorySource.item(.with { $0.resource = original })
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let quick = QuickZIP(downloads: root, board: board)
            await quick.start([folder, row], in: browser).value
            try #require(browser.archiveError == nil)
            let reader = try ArchiveReader(root.appending(path: "Archive.zip"))
            #expect(try reader.next()?.path == "subfolder")
            #expect(try reader.next()?.path == "subfolder/document")
            #expect(try reader.next() == nil)
            let change = board.changeCount
            try Data("changed".utf8).write(to: child, options: .atomic)
            await quick.start([folder, row], in: browser).value
            #expect(browser.archiveError != nil && board.changeCount == change)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Archive 2.zip").path))
        }
    }

    @Test func cancelledQueueJobDoesNotCopy() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["file"]) { browser, root in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("keep", forType: .string)
            let actions = try #require(browser.localFiles?.actions)
            let queue = JobQueue()
            queue.bind(actions)
            await queue.refresh()
            await queue.change(.manual(true))
            try #require(queue.editError == nil)
            let folder = root.appending(path: "subfolder")
            let file = try #require(browser.visibleItems.first { $0.kind == .file })
            let task = QuickZIP(downloads: folder, board: board).start([file], in: browser)
            for _ in 0..<100 {
                if try await !actions.listJobs().isEmpty { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let job = try #require(try await actions.listJobs().first)
            _ = try await actions.control(.cancel, in: actions.job(job))
            await task.value
            #expect(browser.archiveError == nil && browser.archiveNotice == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
            #expect(board.string(forType: .string) == "keep")
        }
    }

    @Test func writeFailureKeepsTheZIPAndReportsTheSavedName() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["CON.txt"]) { browser, root in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let item = try #require(browser.visibleItems.first { $0.kind == .file })
            let quick = QuickZIP(downloads: root, board: board) { _, _, _ in
                throw ActionFailure.rejected("无法写入剪贴板。")
            }
            await quick.start([item], in: browser).value
            #expect(browser.archiveError?.contains("_CON.txt.zip") == true)
            #expect(browser.archiveError?.contains("无法写入剪贴板") == true)
            let reader = try ArchiveReader(root.appending(path: "_CON.txt.zip"))
            #expect(try reader.next()?.path == "_CON.txt")
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "CON.txt").path))
        }
    }
}
