import Foundation
import Testing
@testable import Folio

@MainActor
struct RecentFilesTests {
    private func feed(_ files: [RecentFile]) -> RecentFiles {
        RecentFiles { SpotlightRecentFiles.Results { $0.yield(files) } }
    }

    @Test func sidebarKeepsOnlyMatchingRowsAcrossQueryShutdown() async throws {
        let names = (1...6).map { "Test\($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, folder in
            let source = try #require(browser.localFiles?.context.source)
            let files = names.map { RecentFile(url: folder.appending(path: $0), opened: .distantPast) }
            var starts = 0
            var sender: SpotlightRecentFiles.Results.Continuation?
            let service = RecentFiles {
                starts += 1
                let pair = SpotlightRecentFiles.Results.makeStream()
                sender = pair.continuation
                if starts == 1 { sender?.yield(files) }
                return pair.stream
            }
            let sidebar = service.sidebar(source: source, visibility: .init(), excludeHidden: true)
            let watch = Task { await sidebar.observe(service) }
            for _ in 0..<100 where sidebar.items == nil { try await Task.sleep(for: .milliseconds(10)) }
            watch.cancel()
            await watch.value
            let rows = try #require(sidebar.items)
            #expect(rows.map(\.name) == Array(names.prefix(5)))
            try await Task.sleep(for: .milliseconds(1200))

            let hidden = service.sidebar(source: source, visibility: .init(), excludeHidden: false)
            #expect(hidden.items == nil)
            var rules = VisibilitySettings()
            rules.respectGitignore = true
            #expect(service.sidebar(source: source, visibility: rules, excludeHidden: true).items == nil)
            let other = FolioSourceKey(instanceID: "other", sourceID: "local")
            #expect(service.sidebar(source: other, visibility: .init(), excludeHidden: true).items == nil)
            let reopened = service.sidebar(source: source, visibility: .init(), excludeHidden: true)
            #expect(reopened === sidebar)
            let refresh = Task { await reopened.observe(service) }
            defer { refresh.cancel() }
            for _ in 0..<100 where starts < 2 { try await Task.sleep(for: .milliseconds(10)) }
            try #require(starts == 2)
            #expect(reopened.items?.count == 5)
            let anotherWindow = Task { await reopened.observe(service) }
            await Task.yield()
            anotherWindow.cancel()
            await anotherWindow.value
            #expect(starts == 2)
            let original = try #require(rows.first?.resource)
            #expect(await RecentFiles.canCopyPath(files[0].url, for: original))
            try FileManager.default.moveItem(at: files[0].url, to: folder.appending(path: "moved.txt"))
            try Data().write(to: files[0].url)
            #expect(await !RecentFiles.canCopyPath(files[0].url, for: original))
            try FileManager.default.removeItem(at: files[1].url)
            sender?.yield(Array(files[1...3]))
            for _ in 0..<100 where reopened.items?.count != 2 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(reopened.items?.map(\.name) == Array(names[2...3]))
            sender?.yield([])
            for _ in 0..<100 where reopened.items?.count != 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(service.sidebar(source: source, visibility: .init(), excludeHidden: true).items?.isEmpty == true)
            sender?.finish(throwing: DirectoryFailure("Unavailable"))
            await refresh.value
            #expect(reopened.failure != nil && reopened.items?.isEmpty == true)
            let retry = Task { await reopened.observe(service) }
            defer { retry.cancel() }
            for _ in 0..<100 where starts < 3 { try await Task.sleep(for: .milliseconds(10)) }
            sender?.yield(Array(files.suffix(2)))
            for _ in 0..<100 where reopened.failure != nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(reopened.failure == nil && reopened.items?.count == 2)
        }
    }

    @Test func sidebarAndFullListShareOrderAndFilterRealFiles() async throws {
        let names = (1...7).map { "Test\($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, folder in
            let context = try #require(browser.localFiles?.context)
            let manager = FileManager.default
            try manager.createDirectory(at: folder.appending(path: ".Trash"), withIntermediateDirectories: false)
            let invalid = ["subfolder", "absent", ".Trash/deleted.txt", ".secret", "link", "Test.app", "locked"]
            for name in [".secret", ".Trash/deleted.txt", "locked", "subfolder/Test7.txt"] {
                try Data().write(to: folder.appending(path: name))
            }
            try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.appending(path: "locked").path)
            try manager.createDirectory(at: folder.appending(path: "Test.app"), withIntermediateDirectories: false)
            try manager.createSymbolicLink(at: folder.appending(path: "link"), withDestinationURL: folder.appending(path: names[0]))
            let dates = (names + ["Test4.txt", "subfolder/Test7.txt"] + invalid).enumerated().map {
                RecentFile(url: folder.appending(path: $0.element), opened: Date(timeIntervalSince1970: Double($0.offset)))
            }
            let service = feed(dates)
            var query = DirectoryQuery(location: .recentFiles(source: context.source), ascending: true,
                                       text: "", locate: false, excludeHidden: true)
            query.visibility.layers = [VisibilityLayer(rules: [VisibilityRule(pattern: "Test6.txt")])]
            let first = try await service.directory(query, limit: 5)
            let all = try await service.directory(query)
            #expect(first.items.map(\.name) == ["Test7.txt", "Test4.txt", "Test7.txt", "Test5.txt", "Test3.txt"])
            #expect(first.items.map(\.id) == all.items.prefix(5).map(\.id))
            #expect(Set(all.items.map(\.id)).count == 7)
            #expect(first.recentSnapshot == all.recentSnapshot)
            query.excludeHidden = false
            let expanded = try await service.directory(query)
            #expect(expanded.items.count == 9)
            #expect(expanded.items.contains { $0.name == ".secret" })
            #expect(!expanded.items.contains { $0.name == "deleted.txt" })
            query = DirectoryQuery(location: query.location, ascending: true, text: "T6", locate: false)
            let filtered = try await service.directory(query)
            #expect(filtered.items.map(\.name) == ["Test6.txt"])
            #expect(filtered.locatedID == filtered.items.first?.id)
        }
    }

    @Test func calendarBucketsAreDisjointAcrossMidnightAndDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10)))
        let items = try [0, 1, 2, 6, 7, 60].map { age in
            let opened = try #require(calendar.date(byAdding: .day, value: -age, to: now))
            return BrowserItem(id: String(age), name: "x", kind: .file,
                               recentFile: RecentFile(url: URL(filePath: "/x"), opened: opened))
        }
        let groups = GroupedSnapshot.recentFiles(items, now: now, calendar: calendar)
        #expect(groups.groups.map(\.memberIDs) == [["0"], ["1"], ["2", "6"], ["7", "60"]])
        #expect(groups.visibleRows(collapsedPaths: [RecentPeriod.week.path]).count == 8)
        #expect(groups.summary.itemCount == 6)
    }

    @Test func navigationFilteringRestorationAndRevealPreserveIdentity() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, folder in
            let local = try #require(browser.localFiles)
            let context = local.context
            let files = ["B.txt", "A.txt"].enumerated().map {
                RecentFile(url: folder.appending(path: $0.element), opened: Date(timeIntervalSince1970: Double($0.offset)))
            }
            context.recentFiles = feed(files)
            let original = try #require(browser.currentLocation)
            let recent = BrowserLocation.recentFiles(source: context.source)
            browser.navigate(to: recent)
            await browser.loadPending()
            #expect(browser.tabTitle == "最近使用")
            #expect(!BrowserNameCommand.newFolder.isAvailable(in: browser))
            #expect(!BrowserNameCommand.newFile.isAvailable(in: browser))
            #expect(!BrowserNameCommand.newClipboardFile.isAvailable(in: browser))
            #expect(browser.currentLocation?.nativeDirectoryPath == nil)
            let item = try #require(browser.visibleItems.last)
            let target = try #require(item.resource)
            browser.updateFilter("A")
            await browser.loadPending()
            #expect(browser.visibleItems.map(\.name) == ["A.txt"])
            browser.retryLoad()
            await browser.loadPending()
            #expect(browser.filterQuery == "A" && browser.visibleItems.map(\.name) == ["A.txt"])
            browser.navigate(to: recent)
            await browser.loadPending()
            browser.select([item.id])
            #expect(browser.focusedItem?.name == "B.txt")
            let saved = try #require(browser.savedBrowser)
            let restored = BrowserState(client: local)
            restored.restore(try JSONDecoder().decode(SavedBrowser.self, from: JSONEncoder().encode(saved)))
            #expect(restored.tabTitle == "最近使用")
            await restored.loadPending()
            #expect(restored.showsRecentFiles)
            #expect(restored.focusedItem?.resource?.id == target.id)
            #expect(restored.savedBrowser?.recentDirectories == [original])
            restored.showRecentFile(target)
            await restored.loadPending()
            #expect(restored.currentLocation == original)
            #expect(restored.selectedItems.first?.resource?.id == target.id)
            #expect(restored.savedBrowser?.recentDirectories.isEmpty == true)
            #expect(restored.goBack())
            await restored.loadPending()
            #expect(restored.showsRecentFiles)
            #expect(restored.goForward())
            await restored.loadPending()
            #expect(restored.currentLocation == original)
        }
    }

    @Test func sidebarRevealClearsFilterAndRejectsReplacedFile() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.zip"]) { browser, folder in
            let original = try #require(browser.currentLocation)
            browser.toggleHiddenItems()
            #expect(!browser.sidebarShowsHidden(using: browser.visibility))
            browser.toggleHiddenItems()
            await browser.loadPending()
            let target = try #require(browser.visibleItems.first { $0.name == "A.txt" }?.resource)
            let archive = try #require(browser.visibleItems.first { $0.name == "B.zip" }?.resource)
            browser.updateFilter("B")
            await browser.loadPending()
            browser.openArchive(archive)
            try #require(browser.archive != nil)
            browser.showRecentFile(target)
            await browser.loadPending()
            #expect(browser.archive == nil && browser.filterQuery.isEmpty)
            #expect(browser.selectedItems.map(\.resource) == [target])
            #expect(!browser.canGoBack)

            let child = folder.appending(path: "subfolder/A.txt")
            try Data().write(to: child)
            let stale = try LocalFiles.resource(at: child, source: target.id.source)
            try FileManager.default.moveItem(at: child, to: folder.appending(path: "moved.txt"))
            try Data().write(to: child)
            browser.showRecentFile(stale)
            await browser.loadPending()
            #expect(browser.errorMessage != nil && browser.currentLocation == original)
            #expect(browser.selectedItems.map(\.resource) == [target])
        }
    }

    @Test func openVerifiesIdentityAfterReplacement() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, folder in
            let context = try #require(browser.localFiles?.context)
            let file = folder.appending(path: "A.txt")
            context.recentFiles = feed([RecentFile(url: file, opened: .now)])
            browser.navigate(to: .recentFiles(source: context.source))
            await browser.loadPending()
            let item = try #require(browser.visibleItems.first)
            let handler = BrowserOpenTests.Handler()
            let command = BrowserOpen(handler: handler)
            let first = try #require(command.activate(item, in: browser, from: browser.currentLocation))
            await first.value
            #expect(handler.calls.map { $0.0 } == [file])
            let preview = try #require(LocalPreview(browser: browser))
            #expect(preview.url(in: browser) == file)
            try FileManager.default.moveItem(at: file, to: folder.appending(path: "moved.txt"))
            try Data().write(to: file)
            #expect(preview.url(in: browser) == nil)
            let second = try #require(command.activate(item, in: browser, from: browser.currentLocation))
            await second.value
            #expect(handler.calls.count == 1)
            #expect(browser.openFailures?.items.first?.id == item.id)
        }
    }

    @Test func queryFailureRetriesThenObservesUpdatesAndStopsOnNavigation() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, folder in
            let context = try #require(browser.localFiles?.context)
            let (changes, sender) = SpotlightRecentFiles.Results.makeStream()
            defer { sender.finish() }
            var count = 0
            context.recentFiles = RecentFiles {
                count += 1
                if count == 1 { return SpotlightRecentFiles.Results { $0.finish(throwing: DirectoryFailure("失败")) } }
                return changes
            }
            let original = browser.currentLocation
            let recent = BrowserLocation.recentFiles(source: context.source)
            browser.navigate(to: recent)
            await browser.loadPending()
            #expect(browser.failedLocation == recent)
            #expect(browser.currentLocation == original)
            sender.yield([])
            browser.retryLoad()
            await browser.loadPending()
            #expect(browser.showsRecentFiles && browser.visibleItems.isEmpty)
            let removed = folder.appending(path: "removed")
            try FileManager.default.createDirectory(at: removed, withIntermediateDirectories: false)
            let reference = try SavedResource(LocalFiles.resource(at: removed, source: context.source))
            let store = try FavoriteStore(url: context.dataDirectory.appending(path: "favorites.json"))
            let favorite = Favorite(.location(reference), name: "Removed")
            try store.add(favorite)
            try FileManager.default.removeItem(at: removed)
            browser.navigate(to: BrowserLocation(reference.location), favorite: FavoriteNavigation(
                entry: favorite, space: SpaceConfiguration(), store: store, presentation: FavoritePresentation()
            ))
            await browser.loadPending()
            try #require(browser.showsRecentFiles && browser.subscriptionID != nil)
            let task = Task { await browser.observeDirectory() }
            defer { task.cancel() }
            sender.yield([RecentFile(url: folder.appending(path: "A.txt"), opened: .now)])
            for _ in 0..<100 where browser.visibleItems.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(browser.visibleItems.map(\.name) == ["A.txt"])
            #expect(count == 2)
            #expect(browser.goBack())
            await browser.loadPending()
            sender.yield([])
            await task.value
            #expect(browser.currentLocation == original && browser.visibleItems.count == 2)
        }
    }
}
