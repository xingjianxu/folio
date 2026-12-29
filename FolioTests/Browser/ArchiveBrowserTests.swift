import Foundation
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
            shelf.collect([one], into: shelf.current.id)
            browser.select([two.id])
            let plan = try ArchivePlan(.shelf(shelf.current), browser: browser, shelf: shelf)
            let job = try await plan.submit(.init(name: "shelf.zip"), destination: plan.origin)
            try store.edit(shelf.current.id) { $0.clear() }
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
