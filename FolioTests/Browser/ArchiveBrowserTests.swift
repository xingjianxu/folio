import Foundation
#if os(macOS)
import SwiftUI
#endif
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ArchiveBrowserTests {
    private func create(_ browser: BrowserState, names: [String], settings: ArchiveSettings,
                        password: String = "") async throws -> FolioResource {
        let selection = browser.visibleItems.filter { names.contains($0.name) }
        let plan = try ArchivePlan(.create(selection), browser: browser)
        let job = try await plan.submit(settings, destination: plan.origin, password: password)
        let done = try await plan.localFiles.actions.watch(job.summary)
        try #require(done.summary.state == .succeeded)
        return try #require(done.items.first?.output)
    }

    @Test func realDirectoryOpenFilterPreviewEditAndExtractToChosenDirectory() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["one.txt", "two.txt", "add.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            try Data("first".utf8).write(to: root.appending(path: "one.txt"))
            let target = try #require(browser.visibleItems.first { $0.kind == .directory }?.resource)
            let zip = try await create(browser, names: ["one.txt", "two.txt"], settings: .init(name: "files.zip"))
            browser.retryLoad()
            await browser.loadPending()
            let row = try #require(browser.visibleItems.first { $0.resource?.id == zip.id })
            browser.select([row.id])
            BrowserOpen.shared.begin(in: browser)
            let session = try #require(browser.archive)
            try await session.open(zip)
            #expect(session.canEdit)
            session.filter = "one"
            try await session.refresh(#require(session.filterRequest))
            #expect(session.entries.map(\.displayName) == ["one.txt"])
            let first = try #require(session.entries.first)
            let info = try await localFiles.actions.inspectArchive(first, preview: true)
            #expect(info.hasCompressionRatio && info.encoding == "UTF-8" && info.content == Data("first".utf8))
            #expect(first.archiveCompressionRatio == info.compressionRatio)
            #expect(first.archivePackedBytes != nil && first.hasModifiedUnixMillis)
            #expect(ArchiveColumn.encrypted.label(for: first) == "未加密")
            let all = try await session.extractAll()
            #expect(all.groups(all.defaults))
            let settings = all.defaults
            #expect(settings.name == "files")
            let add = TransferSources(sources: [.localFile(Data(root.appending(path: "add.txt").path.utf8))])
            let folder = try #require(session.directory)
            for index in 0..<3 {
                let action: ArchiveOperation
                switch index {
                case 0: action = .add(folder, add)
                case 1: action = .rename(try #require(session.entries.first { $0.displayName == "add.txt" }))
                default: action = .remove([try #require(session.entries.first { $0.displayName == "new.txt" })])
                }
                let plan = try ArchivePlan(action, browser: browser)
                let job = try await plan.submit(.init(name: "new.txt"), destination: nil)
                try await plan.follow(job, destination: nil)
            }
            #expect(session.entries.map(\.displayName) == ["one.txt", "two.txt"])
            await #expect(throws: (any Error).self) { try await localFiles.actions.inspectArchive(first, preview: true) }
            let member = try #require(session.entries.first)
            let extract = try ArchivePlan(.extract([member], root: nil), browser: browser)
            let job = try await extract.submit(.init(), destination: target)
            try await extract.follow(job, destination: target)
            await browser.loadPending()
            #expect(browser.archive == nil && browser.currentLocation == target.transferLocation)
            #expect(browser.selectedItems.map(\.name) == ["one.txt"])
            #expect(try Data(contentsOf: root.appending(path: "subfolder/one.txt")) == Data("first".utf8))
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "subfolder/two.txt").path))
        }
    }

    @Test(arguments: [false, true])
    func explicitEntryWinsOverConcurrentFilter(filterFirst: Bool) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Other.txt"]) { browser, root in
            try Data("child".utf8).write(to: root.appending(path: "subfolder/Child.txt"))
            let zip = try await create(browser, names: ["subfolder", "Other.txt"], settings: .init(name: "filter.zip"))
            let localFiles = try #require(browser.localFiles)
            let (started, signal) = AsyncStream<Void>.makeStream()
            let (resume, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            var pauseNextPage = false
            let session = ArchiveSession(localFiles: localFiles, file: zip) { request in
                let result = try await localFiles.page(for: request)
                if pauseNextPage {
                    pauseNextPage = false
                    signal.finish()
                    for await _ in resume {}
                }
                return result
            }
            try await session.open(zip)
            let folder = try #require(session.entries.first { $0.capabilities.list })
            session.filter = folder.displayName
            let request = try #require(session.filterRequest)

            pauseNextPage = true
            if filterFirst {
                let filtering = Task {
                    defer { signal.finish() }
                    try await session.refresh(request)
                }
                for await _ in started {}
                try #require(session.busy && !session.isNavigating)
                #expect(session.entries.contains(folder))
                try await session.enter(folder)
                release.finish()
                try await filtering.value
            } else {
                let entering = Task {
                    defer { signal.finish() }
                    try await session.enter(folder)
                }
                for await _ in started {}
                try #require(session.isNavigating)
                #expect(session.filterRequest == nil)
                try await session.refresh(request)
                release.finish()
                try await entering.value
            }

            try await session.refresh(request)
            #expect(session.directory?.id == folder.id)
            #expect(session.entries.map(\.displayName) == ["Child.txt"])
            #expect(session.filter.isEmpty && !session.busy)
            try await session.back()
            #expect(session.filter == folder.displayName)
            #expect(session.entries == [folder])
            #expect(session.selected == [folder])
        }
    }

    @Test func failedEntryRearmsTheQueuedFilter() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["broken.zip", "Other.txt"]) { browser, _ in
            let zip = try await create(browser, names: ["broken.zip", "Other.txt"], settings: .init(name: "filter.zip"))
            let localFiles = try #require(browser.localFiles)
            let session = ArchiveSession(localFiles: localFiles, file: zip)
            try await session.open(zip)
            let broken = try #require(session.entries.first { $0.displayName == "broken.zip" })
            session.filter = "Other"
            let pending = try #require(session.filterRequest)

            await #expect(throws: (any Error).self) { try await session.enter(broken) }
            #expect(session.path.count == 1 && !session.busy)
            let rearmed = try #require(session.filterRequest)
            #expect(rearmed != pending)
            try await session.refresh(pending)
            #expect(session.entries.count == 2)
            try await session.refresh(rearmed)
            #expect(session.entries.map(\.displayName) == ["Other.txt"])
        }
    }

    @Test func nestedPreviewBackExtractionAndStaleContent() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["text.txt", "broken.zip"]) { browser, root in
            let bytes = Data("verified inner text".utf8)
            try bytes.write(to: root.appending(path: "text.txt"))
            let target = try #require(browser.visibleItems.first { $0.kind == .directory }?.resource)
            _ = try await create(browser, names: ["text.txt"], settings: .init(name: "inside.zip"))
            browser.retryLoad()
            await browser.loadPending()
            let outer = try await create(browser, names: ["inside.zip", "broken.zip"], settings: .init(name: "outside.zip"))
            let url = root.appending(path: "outside.zip")
            let original = try Data(contentsOf: url)
            browser.openArchive(outer)
            let session = try #require(browser.archive)
            try await session.open(outer)
            let bad = try #require(session.entries.first { $0.displayName == "broken.zip" })
            await #expect(throws: (any Error).self) { try await session.enter(bad) }
            #expect(session.path.count == 1 && session.canEdit && session.entries.count == 2)
            session.filter = "inside"
            try await session.refresh(#require(session.filterRequest))
            let inner = try #require(session.entries.first)
            try await session.enter(inner)
            #expect(!session.canEdit && session.path.count == 2 && session.filter.isEmpty)
            #expect(session.root?.member.address.archiveMember.archiveID == inner.id.objectID)
            let text = try #require(session.entries.first)
            #expect(!text.capabilities.write && text.displayName == "text.txt")
            let info = try await session.localFiles.actions.inspectArchive(text, preview: true)
            #expect(info.content == bytes)
            let all = try await session.extractAll()
            #expect(all.defaults.name == "inside")
            try await session.back()
            #expect(session.selected == [inner] && session.filter == "inside" && session.canEdit)
            try await session.enter(inner)
            let plan = try ArchivePlan(.extract([text], root: nil), browser: browser)
            let job = try await plan.submit(.init(), destination: target)
            try await plan.follow(job, destination: target)
            #expect(try Data(contentsOf: root.appending(path: "subfolder/text.txt")) == bytes)
            #expect(try Data(contentsOf: url) == original)
            try original.write(to: url, options: .atomic)
            await #expect(throws: ActionFailure.self) {
                try await session.localFiles.actions.inspectArchive(text, preview: true)
            }
        }
    }

    @Test func nestedLimitRetainsLastDirectoryAndAllowsJumpToOuterMember() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["leaf"]) { browser, root in
            var name = "leaf"
            for level in 1...5 {
                let next = "layer-\(level).zip"
                _ = try await create(browser, names: [name], settings: .init(name: next))
                browser.retryLoad()
                await browser.loadPending()
                name = next
            }
            let file = try #require(browser.visibleItems.first { $0.name == name }?.resource)
            let url = root.appending(path: name)
            let original = try Data(contentsOf: url)
            browser.openArchive(file)
            let session = try #require(browser.archive)
            try await session.open(file)
            let first = try #require(session.entries.first)
            for _ in 1...3 {
                let next = try #require(session.entries.first)
                try await session.enter(next)
            }
            let blocked = try #require(session.entries.first)
            session.selection = [blocked.id.objectID]
            await #expect(throws: ActionFailure.self) { try await session.enter(blocked) }
            #expect(session.selected == [blocked] && session.path.count == 4 && !session.busy)
            try await session.back(to: 0)
            #expect(session.selected == [first] && session.path.count == 1 && session.canEdit)
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test func smartExtractionDoesNotDuplicateSingleRootAndRetainsEmptyDirectories() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let files = FileManager.default
            try files.createDirectory(at: root.appending(path: "subfolder/empty"), withIntermediateDirectories: false)
            let zip = try await create(browser, names: ["subfolder"], settings: .init(perDirectory: true))
            try files.createDirectory(at: root.appending(path: "output"), withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            let target = try #require(browser.visibleItems.first { $0.name == "output" }?.resource)
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            let entry = try #require(session.entries.first)
            try await session.enter(entry)
            #expect(session.entries.map(\.displayName) == ["empty"])
            try await session.back()
            #expect(session.selected.first == entry)
            let all = try await session.extractAll()
            #expect(!all.groups(all.defaults))
            let plan = try ArchivePlan(all, browser: browser)
            let job = try await plan.submit(all.defaults, destination: target)
            try await plan.follow(job, destination: target)
            await browser.loadPending()
            #expect(files.fileExists(atPath: root.appending(path: "output/subfolder/empty").path))
            #expect(browser.selectedItems.map(\.name) == ["subfolder"])
        }
    }

    @Test func passwordCancellationDoesNotSubmitAndSplitArchiveRoundTrips() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["private.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let bytes = Data(repeating: 42, count: 162_000)
            try bytes.write(to: root.appending(path: "private.txt"))
            let password = UUID().uuidString
            let settings = ArchiveSettings(name: "safe.zip", level: 0, volumeKiB: 64, encrypt: true)
            let output = try await create(browser, names: ["private.txt"], settings: settings, password: password)
            browser.navigate(to: output.transferLocation)
            await browser.loadPending()
            #expect(browser.visibleItems.count == 3)
            let part = try #require(browser.visibleItems.first { $0.name.hasSuffix(".001") }?.resource)
            browser.openArchive(part)
            let session = try #require(browser.archive)
            try await session.open(part)
            #expect(!session.canEdit && session.root?.requiresPassword == true)
            let entry = try #require(session.entries.first)
            #expect(ArchiveColumn.encrypted.label(for: entry) == "已加密")
            let jobs = try await localFiles.actions.listJobs(activeOnly: false)
            browser.prepareArchive(.preview(entry))
            browser.archivePlan = nil
            browser.prepareArchive(.extract([entry], root: nil))
            browser.archivePlan = nil
            #expect(try await localFiles.actions.listJobs(activeOnly: false) == jobs)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "safe.zip.parts/private.txt").path))
            await #expect(throws: ActionFailure.self) {
                try await localFiles.actions.inspectArchive(entry, preview: true, password: "invalid")
            }
            let preview = try await localFiles.actions.inspectArchive(entry, preview: true, password: password)
            #expect(preview.content == bytes)
            let operation = try await session.extractAll()
            let plan = try ArchivePlan(operation, browser: browser)
            let job = try await plan.submit(operation.defaults, destination: output, password: password)
            try await plan.follow(job, destination: output)
            #expect(try Data(contentsOf: root.appending(path: "safe.zip.parts/safe/private.txt")) == bytes)
        }
    }

    @Test func shelfCompressionRevalidatesAndDoesNotConsumeBrowserSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["one", "two"]) { browser, root in
            let store = try ShelfStore(url: root.deletingLastPathComponent().appending(path: "shelf.json"))
            let shelf = ShelfSession(store: store, window: WindowSession())
            let one = try #require(browser.visibleItems.first { $0.name == "one" })
            let two = try #require(browser.visibleItems.first { $0.name == "two" })
            await shelf.collect([one], into: shelf.current.id, in: shelf.window.space)
            browser.select([two.id])
            let plan = try ArchivePlan(.shelf(shelf.current), browser: browser, shelf: shelf)
            let job = try await plan.submit(.init(name: "shelf.zip"), destination: plan.origin)
            try await store.edit(shelf.current.id) { $0.clear() }
            await #expect(throws: ActionFailure.self) {
                try await plan.submit(.init(name: "stale.zip"), destination: plan.origin)
            }
            let done = try await plan.localFiles.actions.watch(job.summary)
            let zip = try #require(done.items.first?.output)
            let session = ArchiveSession(localFiles: plan.localFiles, file: zip)
            try await session.open(zip)
            #expect(session.entries.map(\.displayName) == ["one"])
            let member = try #require(session.entries.first)
            let promise = ArchiveDrag.Promise(entry: member, localFiles: plan.localFiles)
            let destination = root.appending(path: "subfolder/one")
            try await promise.write(to: destination)
            #expect(FileManager.default.fileExists(atPath: destination.path))
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "stale.zip").path))
        }
    }

    @Test func lockedOutputCannotBeRedirectedReplacedOrClosed() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["source"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "source" })
            let destination = try #require(browser.visibleItems.first { $0.kind == .directory }?.resource)
            let layout = PaneLayout()
            let a = PaneState(browser: browser)
            let b = PaneState(browser: BrowserState(client: localFiles))
            b.browser.navigate(to: destination.transferLocation)
            await b.browser.loadPending()
            layout.restore(.split(PaneDivider(axis: .horizontal), first: .leaf(.browser(a)), second: .leaf(.browser(b))),
                           active: a.id, target: b.id, lockedTargetID: b.id)
            let plan = try ArchivePlan(.create([item]), browser: browser, layout: layout)
            let settings = plan.operation.defaults
            #expect(plan.fixed?.id == destination.id)
            await #expect(throws: ActionFailure.self) { try await plan.submit(settings, destination: plan.origin) }
            let folder = root.appending(path: "subfolder")
            try FileManager.default.moveItem(at: folder, to: root.appending(path: "old"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            await #expect(throws: DirectoryFailure.self) { try await plan.submit(settings, destination: destination) }
            layout.close(b)
            await #expect(throws: ActionFailure.self) { try await plan.submit(settings, destination: destination) }
            #expect(try await localFiles.actions.listJobs(activeOnly: false).isEmpty)
        }
    }
}

extension ArchiveBrowserTests {
    @Test(arguments: [true, false])
    func renameCannotReplaceImplicitArchiveDirectory(parentFirst: Bool) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["input.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let source = root.appending(path: "input.txt")
            let bytes = Data("untouched".utf8)
            try bytes.write(to: source)
            let url = root.appending(path: "implicit.zip")
            let writer = try ArchiveWriter(url, options: .init(), password: "")
            let names = parentFirst ? ["b.txt", "dir/a.txt"] : ["dir/a.txt", "b.txt"]
            for name in names { try writer.append(source, path: name) }
            try writer.closeAndVerify(url, password: "")
            let before = try Data(contentsOf: url)
            let zip = try LocalFiles.resource(at: url, source: localFiles.context.source)
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            let file = try #require(session.entries.first { $0.displayName == "b.txt" })
            let plan = try ArchivePlan(.rename(file), browser: browser)
            let job = try await plan.submit(.init(name: "dir"), destination: nil)
            let finished = try await localFiles.actions.watch(job.summary)
            #expect(finished.summary.state == .failed)
            #expect(try Data(contentsOf: url) == before)
            for name in names { #expect(try ArchiveReader(url).read(name, limit: 32) == bytes) }
        }
    }

    @Test func archiveEditsUseDirectorySafetyHistory() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["one.txt", "two.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let folder = try #require(browser.currentLocation?.fileLocation)
            _ = try await localFiles.actions.historyPolicy(folder, days: 1)
            let zip = try await create(browser, names: ["one.txt", "two.txt"], settings: .init(name: "safe.zip"))
            let url = root.appending(path: "safe.zip")
            let previous = try Data(contentsOf: url)
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            let first = try #require(session.entries.first)
            let plan = try ArchivePlan(.remove([first]), browser: browser)
            let started = try await plan.submit(.init(), destination: nil)
            let finished = try await localFiles.actions.watch(started.summary)
            try #require(finished.summary.state == .succeeded)
            #expect(try Data(contentsOf: url) != previous)
            try await localFiles.actions.restoreSafety(finished.summary, index: 0)
            #expect(try Data(contentsOf: url) == previous)
            await #expect(throws: ActionFailure.self) {
                try await localFiles.actions.restoreSafety(finished.summary, index: 0)
            }
        }
    }
}

extension ArchiveBrowserTests {
    @Test(arguments: [ArchiveEncoding.gb, .big5])
    func windowsZIPSelectionAndExtraction(_ expected: ArchiveEncoding) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Windows.zip"]) { browser, root in
            let local = try #require(browser.localFiles)
            let url = root.appending(path: "Windows.zip")
            let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Operations/ArchiveFixtures/" + (expected == .gb ? "gbk.zip" : "big5.zip"))
            let original = try Data(contentsOf: fixture)
            try original.write(to: url)
            let file = try LocalFiles.resource(at: url, source: local.context.source)
            let session = ArchiveSession(localFiles: local, file: file)
            try await session.open(file)
            #expect(session.root?.encoding == expected.rawValue)
            let first = try #require(session.entries.first { $0.displayName == "中文.txt" })
            try await session.changeEncoding(.oem)
            #expect(session.root?.encoding == "CP437")
            #expect(!session.entries.contains { $0.displayName == "中文.txt" })
            #expect(session.entries.contains { $0.displayName == "通用.txt" })
            #expect(session.entries.contains { $0.displayName == "编码标记.txt" })
            // A second pane's original selection must still resolve.
            #expect(try await local.actions.inspectArchive(first, preview: true).content == Data("Folio0".utf8))
            await #expect(throws: ActionFailure.self) { try await session.changeEncoding(.utf8) }
            #expect(session.root?.encoding == "CP437")
            try await session.changeEncoding(expected)
            let corrected = try #require(session.entries.first { $0.displayName == "中文.txt" })
            let info = try await local.actions.inspectArchive(corrected, preview: true)
            #expect(info.encoding == expected.rawValue && info.content == Data("Folio0".utf8))
            let plan = try ArchivePlan(.extract([corrected], root: nil), browser: browser)
            let job = try await plan.submit(.init(), destination: plan.origin)
            try await plan.follow(job, destination: plan.origin)
            #expect(try Data(contentsOf: root.appending(path: "中文.txt")) == info.content)
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test func editingLegacyZIPPreservesOriginalNames() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["legacy.zip"]) { browser, root in
            let local = try #require(browser.localFiles)
            let url = root.appending(path: "legacy.zip")
            let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Operations/ArchiveFixtures/gbk.zip")
            try Data(contentsOf: fixture).write(to: url)
            let file = try LocalFiles.resource(at: url, source: local.context.source)
            browser.openArchive(file)
            let session = try #require(browser.archive)
            try await session.open(file, encoding: .oem)
            let remove = try #require(session.entries.first { $0.displayName == "通用.txt" })
            let plan = try ArchivePlan(.remove([remove]), browser: browser)
            let started = try await plan.submit(.init(), destination: nil)
            try await plan.follow(started, destination: nil)
            #expect(session.root?.encodingChoice == .oem)
            #expect(!session.entries.contains { $0.displayName == "通用.txt" })
            #expect(!session.entries.contains { $0.displayName == "中文.txt" })
            try await session.changeEncoding(.gb)
            let restored = try #require(session.entries.first { $0.displayName == "中文.txt" })
            #expect(try await local.actions.inspectArchive(restored, preview: true).content == Data("Folio0".utf8))
            #expect(try ArchiveReader(url).read("中文.txt", limit: 128) == Data("Folio0".utf8))
        }
    }

    @Test func hiddenSevenZipHeadersAndVolumes() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["秘密.txt"]) { browser, root in
            let data = Data(repeating: 38, count: 153000)
            try data.write(to: root.appending(path: "秘密.txt"))
            let password = "档案-123"
            let settings = ArchiveSettings(name: "分卷.7z", level: 0, volumeKiB: 64, encrypt: true,
                                           format: .seven, hideNames: true)
            let output = try await create(browser, names: ["秘密.txt"], settings: settings, password: password)
            let local = try #require(browser.localFiles)
            browser.navigate(to: output.transferLocation)
            await browser.loadPending()
            let part = try #require(browser.visibleItems.first { $0.name == "分卷.7z.001" }?.resource)
            let session = ArchiveSession(localFiles: local, file: part)
            await #expect(throws: ArchiveReader.PasswordRequired.self) { try await session.open(part) }
            #expect(session.needsPassword && session.entries.isEmpty)
            await #expect(throws: (any Error).self) { try await session.open(part, password: "wrong") }
            try await session.open(part, password: password)
            #expect(!session.needsPassword && !session.canEdit)
            let entry = try #require(session.entries.first)
            #expect(entry.displayName == "秘密.txt")
            #expect(try await local.actions.inspectArchive(entry, preview: true, password: password).content == data)
            await #expect(throws: ArchiveReader.PasswordRequired.self) { try await local.actions.inspectArchive(part) }
            try FileManager.default.removeItem(at: root.appending(path: "分卷.7z.parts/分卷.7z.002"))
            await #expect(throws: ActionFailure.self) { try await session.open(part, password: password) }
        }
    }

    @Test func folderCompressionHonorsSelectedFormat() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            var settings = ArchiveSettings(name: "资料.zip", perDirectory: true, volumeKiB: 64, encrypt: true)
            settings.select(.xz)
            #expect(settings.name == "资料.tar.xz" && !settings.encrypt && settings.volumeKiB == 0)
            let output = try await create(browser, names: ["subfolder"], settings: settings)
            #expect(output.displayName == "subfolder.tar.xz")
            let reader = try ArchiveReader(root.appending(path: output.displayName))
            #expect(try reader.next()?.directory == true)
        }
    }

    @Test func nestedEncodingChangePreservesOuterSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["inside.zip"]) { browser, root in
            let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Operations/ArchiveFixtures/gbk.zip")
            try Data(contentsOf: fixture).write(to: root.appending(path: "inside.zip"))
            let outer = try await create(browser, names: ["inside.zip"], settings: .init(name: "outer.7z", format: .seven))
            let session = ArchiveSession(localFiles: try #require(browser.localFiles), file: outer)
            try await session.open(outer)
            let inner = try #require(session.entries.first)
            try await session.enter(inner)
            try await session.enter(#require(session.entries.first { $0.displayName == "项目计划" }))
            try await session.changeEncoding(.oem)
            #expect(session.path.count == 2 && session.root?.encoding == "CP437" && !session.canEdit)
            try await session.changeEncoding(.automatic)
            #expect(session.entries.contains { $0.displayName == "中文.txt" })
            try await session.back()
            #expect(session.selected == [inner] && session.root?.format == "7z")
        }
    }
}

#if os(macOS)
extension ArchiveBrowserTests {
    @Test func memberMenuAndDragUseTheSameCheckedOrClickedRows() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["one.txt", "two.txt"]) { browser, _ in
            let zip = try await create(browser, names: ["one.txt", "two.txt", "subfolder"],
                                       settings: .init(name: "selection.zip"))
            let window = WindowSession()
            let layout = window.workspace.layout
            let pane = PaneState(browser: browser)
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            var context = CommandContext(layout: layout, presentation: CommandPresentation())
            context.window = ShortcutWindow(session: window, favorites: FavoritePresentation()) { _ in
                Issue.record("Resolving a member hint ran a command")
            }
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            let list = session.list
            let one = try #require(list.visibleItems.first { $0.name == "one.txt" })
            let two = try #require(list.visibleItems.first { $0.name == "two.txt" })
            let folder = try #require(list.visibleItems.first { $0.kind == .directory })
            var profile = SettingsProfile()
            @MainActor func menu(_ hit: BrowserItem?) throws -> NSMenu {
                let target = try #require(ContextMenuTarget(browser: list, item: hit, layout: layout,
                                                             presentation: context.presentation))
                return FileMenu(target: target, preview: nil, shortcuts: MenuShortcuts(context: context, profile: profile),
                                listHasFocus: true).makeMenu(settings: .init())
            }

            list.select([one.id])
            let bindings = [
                ShortcutBinding(.window(.extract), [.init("e")]),
                ShortcutBinding(.window(.previewMember), [.init("p")]),
                ShortcutBinding(.window(.renameMember), [.init("r")]),
                ShortcutBinding(.window(.removeMembers), [.init("d")]),
                ShortcutBinding(.open, [.init("o")]),
                ShortcutBinding(.window(.addMembers), [.init("a")])
            ]
            try profile.set(.shortcuts(.init(rows: bindings)), for: .shortcuts)
            let checked = try menu(one)
            #expect(!checked.allowsContextMenuPlugIns)
            #expect(checked.item(withTitle: "预览")?.keyEquivalent == "p")
            #expect(checked.item(withTitle: "提取所选…")?.keyEquivalent == "e")
            #expect(checked.item(withTitle: "重命名成员…")?.keyEquivalent == "r")
            #expect(checked.item(withTitle: "从压缩包移除…")?.keyEquivalent == "d")
            let outside = try menu(two)
            #expect(outside.items.allSatisfy { $0.keyEquivalent.isEmpty })
            let extract = try #require(outside.items.firstIndex { $0.title == "提取所选…" })
            outside.performActionForItem(at: extract)
            guard case let .extract(items, _) = browser.archivePlan?.operation else {
                Issue.record("The menu failed to extract the clicked row")
                return
            }
            #expect(items.map(\.id.objectID) == [two.id])
            browser.archivePlan = nil
            #expect(try menu(nil).item(withTitle: "添加文件或文件夹…")?.keyEquivalent == "a")
            #expect(checked.item(withTitle: "移入废纸篓…") == nil)
            list.selectionMode = .checkbox
            list.focusRow(folder.id)
            #expect(try menu(folder).item(withTitle: "进入文件夹")?.keyEquivalent == "o")
            #expect(try menu(folder).item(withTitle: "提取所选…")?.keyEquivalent == "")
            #expect(session.selection == [one.id])
            list.setChecked(true, for: two.id)
            outside.performActionForItem(at: extract)
            #expect(browser.archivePlan == nil)
            let multi = try menu(two)
            #expect(multi.item(withTitle: "重命名成员…") == nil)
            #expect(multi.item(withTitle: "提取所选…")?.keyEquivalent == "e")
            let dragTarget = try #require(ContextMenuTarget(browser: list, item: one, layout: nil, presentation: nil))
            #expect(dragTarget.isCurrent)
            #expect(dragTarget.items.count == 2)
            #expect(dragTarget.items.allSatisfy { $0.resource?.capabilities.read == true })
            #expect(session.canActOnMembers)
            let batch = try #require(ArchiveDrag(list: list, hit: one))
            #expect(Set(batch.providers.keys) == [one.id, two.id])
            #expect(batch.providers.values.allSatisfy { $0.userInfo is ArchiveDrag.Promise })
            #expect(ArchiveDrag(list: list, hit: folder)?.members.map(\.id.objectID) == [folder.id])
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(try menu(two).items.allSatisfy { $0.keyEquivalent.isEmpty })
            #expect(try menu(nil).items.allSatisfy { $0.keyEquivalent.isEmpty })
            session.filter = "unloaded"
            #expect(ArchiveDrag(list: list, hit: one) == nil)
            #expect(try menu(one).items.isEmpty)
            session.filter = ""
            browser.archive = nil
            #expect(ArchiveDrag(list: list, hit: one) == nil)
            #expect(try menu(one).items.isEmpty)
        }
    }
}
#endif

extension ArchiveBrowserTests {
    @Test func archiveHistoryRestoresFiltersSiblingsAndForwardBookmark() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["before.txt"]) { browser, root in
            let files = FileManager.default
            try files.createDirectory(at: root.appending(path: "subfolder/deep"), withIntermediateDirectories: false)
            try files.createDirectory(at: root.appending(path: "other"), withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            let zip = try await create(browser, names: ["subfolder", "other", "before.txt"],
                                       settings: .init(name: "history.zip"))
            let context = CommandContext(browser: browser)
            let outer = browser.currentLocation
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            #expect(BrowserCommand.back.isAvailable(in: context))
            #expect(!BrowserCommand.forward.isAvailable(in: context))
            let before = try #require(session.entries.first { $0.displayName == "before.txt" })
            session.selection = [before.id.objectID]
            session.list.filterOptions.syntax = .regex
            session.filter = "^sub"
            try await session.refresh(#require(session.filterRequest))
            let folder = try #require(session.entries.first)
            try await session.enter(folder)
            session.list.filterOptions.syntax = .fuzzy
            let deep = try #require(session.entries.first)
            try await session.enter(deep)
            let path = BreadcrumbPath(archive: session)
            #expect(path.text.hasSuffix("/history.zip/subfolder/deep"))
            #expect(path.components.dropLast(3).last?.location == outer)
            let siblings = try await session.siblings(of: folder.transferLocation, at: 1)
            #expect(siblings.map(\.displayName) == ["other"])
            let other = try #require(siblings.first)
            try await session.enterSibling(other, of: folder.transferLocation, at: 1)
            #expect(session.directory == other)
            await #expect(throws: DirectoryFailure.self) {
                try await session.enterSibling(other, of: folder.transferLocation, at: 1)
            }
            try await session.goBack()
            #expect(session.directory == deep && session.canGoForward)
            try await session.goForward()
            #expect(session.directory == other)
            try await session.goBack()
            try await session.goBack()
            #expect(session.directory == folder && session.selected == [deep])
            try await session.goBack()
            #expect(session.filter == "^sub" && session.list.filterOptions.syntax == .regex)
            #expect(session.selected == [folder] && session.entries == [folder])
            BrowserCommand.back.perform(in: context)
            #expect(browser.archive == nil && browser.currentLocation == outer)
            #expect(BrowserCommand.forward.isAvailable(in: context))
            BrowserCommand.forward.perform(in: context)
            let resumed = try #require(browser.archive)
            try await resumed.open(zip)
            #expect(resumed.filter == "^sub" && resumed.selected == [folder] && resumed.canGoForward)
            resumed.filter = ""
            try await resumed.refresh(#require(resumed.filterRequest))
            #expect(resumed.selected == [before])
            resumed.list.selectionMode = .checkbox
            try await resumed.enter(folder)
            #expect(!resumed.canGoForward)
            try await resumed.back()
            #expect(resumed.selected == [before] && resumed.list.focusedID == folder.id.objectID)
            try await resumed.changeEncoding(.automatic)
            #expect(!resumed.canGoBack && !resumed.canGoForward)
            BrowserCommand.parent.perform(in: context)
            #expect(browser.archive == nil && browser.currentLocation == outer)
        }
    }

    #if os(macOS)
    @Test func archiveBreadcrumbShortcutsRequireTheImmediateParent() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            try FileManager.default.createDirectory(at: root.appending(path: "subfolder/deep"),
                                                    withIntermediateDirectories: false)
            let zip = try await create(browser, names: ["subfolder"], settings: .init(name: "paths.zip"))
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            try await session.enter(#require(session.entries.first))
            try await session.enter(#require(session.entries.first))
            let context = CommandContext(browser: browser)
            let bar = BreadcrumbBar(browser: browser, edit: .constant(nil))
            let path = BreadcrumbPath(archive: session)
            var profile = SettingsProfile()
            @MainActor func hints() -> [MenuShortcut?] {
                let bindings = MenuShortcuts(context: context, profile: profile)
                return path.components.suffix(3).map {
                    bar.menu(for: $0, path: path, shortcuts: bindings).items(.navigate).first?.shortcut
                }
            }
            #expect(hints() == [nil, .single(.init(.upArrow, modifiers: .command)), nil])
            try profile.set(.shortcuts(.init(rows: [.init(.parent, [.init("p")])])), for: .shortcuts)
            #expect(hints() == [nil, .single(.init("p")), nil])
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(hints().allSatisfy { $0 == nil })
            try await session.back(to: 0)
            #expect(session.path.count == 1)
            try await session.goBack()
            #expect(session.path.count == 3)
            let original = try Data(contentsOf: root.appending(path: "paths.zip"))
            try original.write(to: root.appending(path: "paths.zip"), options: .atomic)
            await #expect(throws: (any Error).self) { try await session.goForward() }
            #expect(session.path.count == 3 && session.canGoForward)
        }
    }
    #endif
}

extension ArchiveBrowserTests {
    @Test func memberViewsShareSelectionAndKeepLocalCommandsIsolated() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["One.txt", "Two.txt"]) { browser, _ in
            let zip = try await create(browser, names: ["One.txt", "Two.txt", "subfolder"],
                                       settings: .init(name: "members.zip"))
            browser.viewKind = .compact
            browser.iconSize = .large
            browser.select([try #require(browser.visibleItems.first?.id)])
            let original = browser.selectionEntry
            let context = CommandContext(browser: browser)
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            let list = session.list
            #expect(list.presentedKind == .compact && list.iconSize == .large)
            let one = try #require(list.visibleItems.first { $0.name == "One.txt" })
            let two = try #require(list.visibleItems.first { $0.name == "Two.txt" })
            let folder = try #require(list.visibleItems.first { $0.kind == .directory })
            list.select([one.id])
            for kind in [FileViewKind.grid, .gallery, .masonry, .compact, .list] {
                list.viewKind = kind
                #expect(list.presentedKind == kind && session.openTarget == one.resource)
                #expect(list.arrangementAnchor == one.id)
            }
            BrowserCommand.selectAll.perform(in: context)
            #expect(session.selection.count == 3)
            #expect(!BrowserCommand.open.isAvailable(in: context))
            #expect(!BrowserCommand.delete.isAvailable(in: context))
            #expect(!BrowserCommand.name(.rename).isAvailable(in: context))
            BrowserCommand.clearSelection.perform(in: context)
            #expect(session.selection.isEmpty)
            list.selectionMode = .checkbox
            list.setChecked(true, for: two.id)
            list.focusRow(one.id)
            #expect(session.openTarget == one.resource && session.selection == [two.id])
            BrowserCommand.open.perform(in: context)
            guard case .preview(let preview) = browser.archivePlan?.operation else {
                Issue.record("Expected focused member preview")
                return
            }
            #expect(preview == one.resource)
            browser.archivePlan = nil
            BrowserCommand.name(.rename).perform(in: context)
            guard case .rename(let renamed) = browser.archivePlan?.operation else {
                Issue.record("Expected checked member rename")
                return
            }
            #expect(renamed == two.resource)
            let edit = try #require(list.nameEdit)
            #expect(edit.name == "Two.txt")
            edit.cancelRename(in: list)
            #expect(browser.archivePlan == nil && list.nameEdit == nil)
            list.selectionMode = .professional
            list.toggleFocusedSelection()
            list.focusRow(folder.id)
            #expect(session.selection == [one.id, two.id] && session.openTarget == folder.resource)
            BrowserCommand.reverseSort.perform(in: context)
            #expect(list.requestID == nil && list.sortSpec != browser.sortSpec)
            browser.archive = nil
            BrowserOpen.shared.activate(one, in: list, from: list.currentLocation)
            #expect(browser.archivePlan == nil && browser.selectedIDs == original.ids && browser.focusedID == original.focus && browser.viewKind == .compact)
        }
    }

    @Test func memberFilterHighlightsFuzzyMatchesAndRejectsStaleSelections() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Photo 10.jpg", "Notes.txt"]) { browser, _ in
            let zip = try await create(browser, names: ["Photo 10.jpg", "Notes.txt", "subfolder"],
                                       settings: .init(name: "filter.zip"))
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            let list = session.list
            let notes = try #require(list.visibleItems.first { $0.name == "Notes.txt" })
            list.select([notes.id])
            list.updateFilter("pht")
            #expect(session.selected.isEmpty && !session.canActOnMembers)
            try await session.refresh(#require(session.filterRequest))
            let photo = try #require(list.visibleItems.first)
            #expect(photo.name == "Photo 10.jpg" && !photo.highlights.isEmpty)
            #expect(list.visibleItems.count == 1 && session.selection.isEmpty)
            list.toggleQuickFind()
            try await session.refresh(#require(session.filterRequest))
            #expect(list.visibleItems.count == 3 && list.focusedID == photo.id)
            list.toggleQuickFind()
            list.filterOptions.syntax = .regex
            list.updateFilter("[")
            try await session.refresh(#require(session.filterRequest))
            #expect(list.filterError != nil && session.openTarget == nil && session.selected.isEmpty)
            list.filterOptions.filterFolders = false
            list.updateFilter("^Photo")
            try await session.refresh(#require(session.filterRequest))
            #expect(list.visibleItems.count == 2 && list.filterError == nil)
            list.updateFilter("")
            try await session.refresh(#require(session.filterRequest))
            #expect(session.selection == [notes.id] && list.visibleItems.count == 3)
        }
    }
}

extension ArchiveBrowserTests {
    @Test func hidingDotfilesPrunesCheckedMembersWithoutStartingLocalLoads() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Readme.txt"]) { browser, root in
            try Data("private".utf8).write(to: root.appending(path: "subfolder/.hidden"))
            let zip = try await create(browser, names: ["subfolder"], settings: .init(name: "dotfiles.zip"))
            browser.openArchive(zip)
            let session = try #require(browser.archive)
            try await session.open(zip)
            try await session.enter(#require(session.entries.first))
            let list = session.list
            let hidden = try #require(list.visibleItems.first { $0.name == ".hidden" })
            let context = CommandContext(browser: browser)
            list.select([hidden.id])
            #expect(session.canExtractSelection)
            BrowserCommand.toggleHiddenItems.perform(in: context)
            #expect(list.requestID == nil && list.visibleItems.isEmpty && list.hiddenCount == 1)
            #expect(session.selection.isEmpty && !session.canExtractSelection)
            BrowserCommand.toggleHiddenItems.perform(in: context)
            #expect(list.visibleItems.first?.id == hidden.id && list.requestID == nil)
            #expect(session.selection.isEmpty)
        }
    }

    private static func makeISO(source: URL, output: URL, flags: [String]) throws {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        tool.arguments = ["makehybrid"] + flags + ["-o", output.path, source.path]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
    }

    private final class StubOpener: SystemFileOpening {
        var opened: [(URL, URL?)] = []
        func chooseApplication() async -> URL? { nil }
        func open(_ url: URL, with application: URL?) async throws -> URL? {
            opened.append((url, application))
            return application
        }
    }

    @Test func opensISOReadOnlyPreviewsAndExtracts() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let stage = URL.temporaryDirectory.appending(path: UUID().uuidString)
            let docs = stage.appending(path: "Docs")
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stage) }
            try Data("hello iso".utf8).write(to: docs.appending(path: "Readme.txt"))
            try Data("second".utf8).write(to: docs.appending(path: "Other.txt"))

            let isoURL = root.appending(path: "Disc.iso")
            try Self.makeISO(source: stage, output: isoURL, flags: ["-iso", "-joliet", "-udf"])

            browser.retryLoad()
            await browser.loadPending()
            let row = try #require(browser.visibleItems.first { $0.name == "Disc.iso" })
            let isoResource = try #require(row.resource)
            let target = try #require(browser.visibleItems.first { $0.kind == .directory }?.resource)

            // Explicit Open With still hands the .iso URL to the selected macOS application (e.g., DiskImageMounter).
            let mounter = URL(filePath: "/System/Library/CoreServices/DiskImageMounter.app")
            let stub = StubOpener()
            let customOpen = BrowserOpen(handler: stub)
            browser.select([row.id])
            await customOpen.begin(in: browser, method: .application(mounter))?.value
            #expect(browser.archive == nil)
            #expect(stub.opened.count == 1)
            #expect(stub.opened.first?.0.lastPathComponent == "Disc.iso")
            #expect(stub.opened.first?.1 == mounter)

            // Default Open browses the .iso directly without mounting.
            BrowserOpen.shared.begin(in: browser)
            let session = try #require(browser.archive)
            try await session.open(isoResource)
            #expect(!session.canEdit)
            #expect(session.root?.format == "UDF")
            let folder = try #require(session.entries.first { $0.displayName == "Docs" && $0.capabilities.list })
            try await session.enter(folder)
            session.filter = "Readme"
            try await session.refresh(#require(session.filterRequest))
            #expect(session.entries.map(\.displayName) == ["Readme.txt"])

            let member = try #require(session.entries.first)
            let localFiles = try #require(browser.localFiles)
            let info = try await localFiles.actions.inspectArchive(member, preview: true)
            #expect(info.content == Data("hello iso".utf8))
            #expect(member.archivePackedBytes == nil && member.archiveCompressionRatio == nil)

            let extract = try ArchivePlan(.extract([member], root: nil), browser: browser)
            let job = try await extract.submit(.init(), destination: target)
            try await extract.follow(job, destination: target)
            await browser.loadPending()
            #expect(browser.archive == nil && browser.currentLocation == target.transferLocation)
            #expect(try Data(contentsOf: root.appending(path: "subfolder/Readme.txt")) == Data("hello iso".utf8))
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "subfolder/Other.txt").path))
        }
    }

    #if os(macOS)
    @Test func hoverPreviewSummarizesISOContents() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let stage = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: stage.appending(path: "Folder"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stage) }
            try Data("a".utf8).write(to: stage.appending(path: "Alpha.txt"))
            try Self.makeISO(source: stage, output: root.appending(path: "Hover.iso"), flags: ["-iso", "-joliet"])

            browser.retryLoad()
            await browser.loadPending()
            let item = try #require(browser.visibleItems.first { $0.name == "Hover.iso" })
            let localFiles = try #require(browser.localFiles)
            let content = try await HoverPreviewContent.load(item, localFiles: localFiles, scale: 2)
            guard case let .summary(total, lines) = content else {
                Issue.record("Expected ISO hover preview summary, got \(content)")
                return
            }
            #expect(total == 2)
            #expect(lines.contains("Alpha.txt"))
            #expect(lines.contains("Folder/"))
        }
    }
    #endif
}
