import AppKit
import Testing
@testable import Folio

@MainActor
struct CommandNavigationTests {
    private func context(_ browser: BrowserState, space: SpaceConfiguration = .init()) throws -> CommandContext {
        let files = try #require(browser.localFiles)
        let window = WindowSession(space: space)
        let pane = PaneState(browser: browser)
        let layout = window.workspace.layout
        layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
        let presentation = CommandPresentation()
        presentation.showsCenter = true
        var context = CommandContext(layout: layout, presentation: presentation)
        let store = try FavoriteStore(url: files.context.dataDirectory.appending(path: "favorites.json"))
        context.window = ShortcutWindow(session: window, favorites: FavoritePresentation(), favoriteStore: store) { _ in }
        return context
    }

    @Test func prefixMatchingRankingAndDistinctTabs() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["初始设计图.txt", "设计图.txt", "设计.txt"]) { browser, _ in
            let ctx = try context(browser)
            let layout = try #require(ctx.layout)
            let files = try #require(browser.localFiles)
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory }?.resource)
            let favorite = Favorite(.location(try SavedResource(folder)), name: "设计素材")
            try ctx.window?.favoriteStore?.add(favorite)
            var other = Favorite(.location(try SavedResource(folder)), name: "另一个空间")
            other.workspaceID = UUID()
            try ctx.window?.favoriteStore?.add(other)
            let space = try #require(ctx.window?.session.space)
            files.context.directoryHistory.record(folder, in: space.id)
            let tab = layout.activePane.selectedTab
            let second = layout.activePane.addTab()
            second.browser.restore(try #require(browser.savedBrowser))
            layout.activePane.selectTab(tab.id)
            @MainActor func results(_ term: String) -> [CommandHit] {
                CommandHit.results(for: CommandQuery(term), in: ctx, indexed: [folder])
            }
            #expect(results("设计").prefix(3).map(\.title) == ["设计.txt", "设计图.txt", "初始设计图.txt"])
            #expect(results("sj txt").first?.match.highlights.isEmpty == false)
            #expect(results("sheji").contains { $0.title == "设计图.txt" })
            #expect(results("*").map(\.title) == [favorite.name])
            #expect(results("*sj").first?.section == .favorites)
            #expect(results("%files").map(\.section) == [.tabs, .tabs])
            #expect(results("~").map(\.section) == [.recent])
            #expect(results("/subfolder").map(\.section) == [.files, .search])
            #expect(results("/").allSatisfy { $0.isFolder })
            #expect(results("/").first?.section == .recent)
            #expect(results(">全选").first?.id == .command(.selectAll))
            #expect(results("").allSatisfy { $0.section == .commands })
            #expect(results("设计").last?.section == .search)

            // The same folder is visible here, in history, in favorites and in
            // two other tabs. Each tab still has its own selection and history.
            let firstChild = layout.activePane.addTab()
            firstChild.browser.navigate(to: folder.transferLocation)
            await firstChild.browser.loadPending()
            let nextChild = layout.activePane.addTab()
            nextChild.browser.restore(try #require(firstChild.browser.savedBrowser))
            layout.activePane.selectTab(tab.id)
            let tabs: [CommandHit.Target] = [firstChild, nextChild].map { .tab(layout.activePane.id, $0.id) }
            for term in ["subfolder", "/subfolder", "/", "%subfolder"] {
                let hits = results(term)
                #expect(hits.filter { $0.section == .tabs && $0.title == "subfolder" }.map(\.id) == tabs)
            }
            #expect(results("/subfolder").map(\.section) == [.files, .tabs, .tabs, .search])
        }
    }

    @Test func workspaceHistoryTracksVisitsAndClearsIndependently() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let files = try #require(browser.localFiles?.context)
            let history = files.directoryHistory
            let space = SpaceConfiguration()
            let other = UUID()
            let child = try #require(browser.visibleItems.first?.destination)
            let root = try #require(browser.directory?.resource)
            browser.navigate(to: child)
            await browser.loadPending(historySpace: space.id)
            browser.retryLoad()
            await browser.loadPending(historySpace: space.id)
            #expect(history.visits(in: space.id).first?.count == 1)
            let saved = try #require(browser.savedBrowser)
            let restored = BrowserState(locationTabOf: browser)
            restored.restore(saved)
            await restored.loadPending(historySpace: space.id)
            try await restored.visitLinkedDirectory(root.transferLocation) { true }
            #expect(history.visits(in: space.id).count == 1)
            browser.goBack()
            await browser.loadPending(historySpace: space.id)
            browser.goForward()
            await browser.loadPending(historySpace: space.id)
            #expect(history.visits(in: space.id).map(\.count) == [2, 1])
            history.record(root, in: other)
            let second = try context(restored, space: space)
            #expect(CommandHit.results(for: CommandQuery("~"), in: second).map(\.title) == ["subfolder", "files"])
            let reopened = DirectoryHistory(folder: files.dataDirectory, source: files.source)
            #expect(reopened.visits(in: space.id).map(\.count) == [2, 1])
            try reopened.clear(space.id)
            let cleared = DirectoryHistory(folder: files.dataDirectory, source: files.source)
            #expect(cleared.visits(in: space.id).isEmpty)
            #expect(cleared.visits(in: other).count == 1)
            #expect(browser.canGoBack)
        }
    }

    @Test func historyLimitsAndRanksDistinctFolders() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let context = try context(browser)
            let history = try #require(browser.localFiles?.context.directoryHistory)
            let space = try #require(context.window?.session.space.id)
            var folder = try #require(browser.directory?.resource)
            for index in 0...200 {
                folder.id.objectID = String(index)
                folder.displayName = "Folder \(index)"
                folder.address.local.path = Data(("/" + folder.displayName).utf8)
                history.record(folder, in: space)
                if index == 100 { history.record(folder, in: space) }
            }
            #expect(history.visits(in: space).count == 200)
            #expect(history.visits(in: space).last?.name == "Folder 1")
            #expect(CommandHit.results(for: CommandQuery("~"), in: context).first?.title == "Folder 200")
            #expect(CommandHit.results(for: CommandQuery("~Folder"), in: context).first?.title == "Folder 100")
        }
    }

    @Test func clipboardAndReplacedOrMissingItems() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["original.md"]) { browser, root in
            let ctx = try context(browser)
            let item = try #require(browser.visibleItems.first { $0.name == "original.md" })
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            try CommandSession.copy(item, pathOnly: false, to: board)
            #expect(board.data(forType: FileClipboard.reference) != nil)
            try CommandSession.copy(item, pathOnly: true, to: board)
            let url = root.appending(path: item.name)
            #expect(board.string(forType: .string) == url.path)
            var called = false
            let session = CommandSession(context: ctx) { _ in called = true }
            session.update("original.md")
            try FileManager.default.moveItem(at: url, to: root.appending(path: "moved"))
            for replace in [false, true] {
                if replace { try Data().write(to: url) }
                session.run(.newTab)
                try await wait { session.notice != nil || called }
                #expect(!called)
                #expect(ctx.layout?.activePane.tabs.count == 1)
            }
            session.cancel()
        }
    }

    @Test func offlineHistoryCannotNavigateOrCreateATab() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let ctx = try context(browser)
            let space = try #require(ctx.window?.session.space.id)
            var folder = try #require(browser.directory?.resource)
            let connection = NetworkConnection(profile: UUID(), name: UUID().uuidString, kind: .sftp, host: "dev")
            let offline = URL(filePath: connection.mountPath, directoryHint: .isDirectory)
            NetworkVolumes.register(.init(connection: connection, volume: .init(path: offline.path, identity: "offline")))
            folder.address.local.path = LocalFiles.path(of: offline)
            browser.localFiles?.context.directoryHistory.record(folder, in: space)
            var called = false
            let session = CommandSession(context: ctx) { _ in called = true }
            session.update("~")
            session.run(.newTab)
            try await wait { session.notice != nil || called }
            #expect(session.notice == MountFailure.offline.message)
            #expect(!called)
            session.cancel()
        }
    }

    @Test func locateFavoriteFileInANewTabAndEnterDirectory() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let ctx = try context(browser)
            let layout = try #require(ctx.layout)
            let files = try #require(browser.localFiles?.context)
            let url = root.appending(path: "subfolder/document.txt")
            try Data().write(to: url)
            let resource = try LocalFiles.resource(at: url, source: files.source)
            try ctx.window?.favoriteStore?.add(Favorite(.file(try SavedResource(resource)), name: "报告"))
            let first = layout.activePane.selectedTab
            let session = CommandSession(context: ctx) { $0?() }
            session.update("*报告")
            session.run(.newTab)
            try await wait { layout.activePane.selectedTab !== first }
            let child = layout.activePane.browser
            await child.loadPending()
            #expect(child.focusedItem?.resource?.id == resource.id)
            #expect(child.currentLocation != browser.currentLocation)
            layout.activePane.selectTab(first.id)
            session.update("/subfolder")
            session.run(.enter)
            try await wait { browser.requestID != nil }
            await browser.loadPending()
            #expect(browser.currentLocation == child.currentLocation)
            #expect(layout.activePane.tabs.count == 2)
            session.cancel()
        }
    }

    @Test func filteredCommandSelectionSurvivesReopeningWithoutMovingTheOriginalList() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Original.md", "Report.txt"]) { browser, _ in
            let ctx = try context(browser)
            let pane = try #require(ctx.layout?.activePane)
            let space = try #require(ctx.window?.session.space.id)
            let history = try #require(browser.localFiles?.context.directoryHistory)
            let original = try #require(browser.visibleItems.first { $0.name == "Original.md" })
            let target = try #require(browser.visibleItems.first { $0.name == "Report.txt" })
            browser.select([original.id], focus: original.id)
            browser.scrollAnchor = original.id
            browser.updateFilter("txt")
            await browser.loadPending(historySpace: space)
            let session = CommandSession(context: ctx) { $0?() }
            session.update("Report")
            session.run(.enter)
            try await wait { browser.revealID == target.id }
            #expect(browser.visibleScrollAnchor == target.id)
            #expect(browser.scrollAnchor == original.id)
            session.cancel()

            let closed = pane.selectedTab
            pane.addTab()
            pane.closeTab(closed.id)
            pane.reopenClosedTab()
            let restored = pane.browser
            await restored.loadPending(historySpace: space)
            #expect(restored.visibleScrollAnchor == target.id)
            #expect(restored.selectedIDs == [target.id])
            restored.updateFilter("")
            await restored.loadPending(historySpace: space)
            #expect(restored.visibleScrollAnchor == original.id)
            #expect(restored.selectedIDs == [original.id])
            #expect(history.visits(in: space).isEmpty)
        }
    }

    @Test func revealExpandsOnlyTheSelectedFilesGroups() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Report.txt", "Other.md"]) { browser, _ in
            let ctx = try context(browser)
            browser.groupSpec = GroupSpec(levels: [.asc(.kind), .asc(.extension())])
            let snapshot = browser.groupedSnapshot(for: browser.visibleItems)
            browser.collapseAllGroups(in: snapshot)
            let item = try #require(browser.visibleItems.first { $0.name == "Report.txt" })
            let unrelated = browser.collapsedGroupPaths.filter { !snapshot.memberIDs(for: $0).contains(item.id) }
            try #require(!unrelated.isEmpty && unrelated.count < browser.collapsedGroupPaths.count)
            let session = CommandSession(context: ctx) { $0?() }
            session.update("Report")
            session.run(.enter)
            try await wait { browser.selectedIDs == [item.id] }
            #expect(browser.collapsedGroupPaths == unrelated)
            #expect(browser.revealID == item.id)
            #expect(browser.scrollAnchor == item.id)
            session.cancel()
        }
    }

    @Test func openHistoryFromAnUnreadableTab() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory }?.resource)
            let path = LocalFiles.path(of: root.appending(path: "missing"))
            let missing = try #require(browser.currentLocation?.replacingPath(path))
            for action in [CommandSession.Action.newTab, .otherPane] {
                let source = BrowserState(locationTabOf: browser)
                source.navigate(to: missing)
                await source.loadPending()
                try #require(source.currentLocation == nil && source.errorMessage != nil)
                let ctx = try context(source)
                let layout = try #require(ctx.layout)
                let space = try #require(ctx.window?.session.space.id)
                source.localFiles?.context.directoryHistory.record(folder, in: space)
                let original = layout.activePane.selectedTab
                let session = CommandSession(context: ctx) { $0?() }
                session.update("%")
                #expect(session.results.map(\.title) == ["无法读取目录"])
                session.update("~")
                session.run(action)
                try await wait { layout.activePane.selectedTab !== original }
                let opened = layout.activePane.browser
                await opened.loadPending()
                #expect(opened.currentLocation == folder.transferLocation)
                #expect(opened.directory?.resource?.id == folder.id)
                session.cancel()
            }
        }
    }

    @Test func targetLockAndSelectionAreNotRetargeted() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["draft.txt"]) { browser, _ in
            let ctx = try context(browser)
            let layout = try #require(ctx.layout)
            let source = layout.activePane
            let target = try #require(layout.split(source, along: .horizontal, tab: source.makeTab()))
            let destination = try #require(browser.visibleItems.first { $0.kind == .directory }?.destination)
            target.browser.navigate(to: destination)
            await target.browser.loadPending()
            layout.activate(source)
            layout.lockTarget(target)
            try #require(layout.lockedTargetID == target.id)
            layout.close(target)
            let command = CommandContext(layout: layout, presentation: try #require(ctx.presentation))
            let session = CommandSession(context: command) { $0?() }
            session.update("draft")
            session.run(.otherPane)
            try await wait { session.notice != nil }
            #expect(session.notice == layout.lockedTargetProblem)
            #expect(layout.panes.count == 1)
            session.cancel()
        }
    }

    @Test func indexScopeLimitsAndLateResultsPreserveChoice() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["design.md"]) { browser, root in
            let ctx = try context(browser)
            let subfolder = root.appending(path: "subfolder")
            for index in 0..<75 {
                try Data().write(to: subfolder.appending(path: "design\(index).txt"))
            }
            let folder = subfolder.appending(path: "design")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let info = try #require(browser.localFiles?.context.information)
            func matches(_ text: String) async throws -> [FolioResource] {
                try await info.commandMatches(CommandQuery(text), visibility: .init(), showHidden: false)
            }
            #expect(try await matches("design").isEmpty)
            var scope = FolioIndexSettingsSetScope()
            scope.path = LocalFiles.path(of: subfolder)
            scope.level = .l1
            _ = try await info.updateIndex(.setScope(scope))
            for _ in 0..<150 {
                if try await info.indexSettings().scopes.first?.progress.state == .completed { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let hits = try await matches("design")
            #expect(hits.count == 50)
            #expect(hits.first?.displayName == "design")
            #expect(hits.allSatisfy { scope.path.covers($0.address.local.path) })
            #expect(try await matches("/design").map(\.displayName) == ["design"])
            let session = CommandSession(context: ctx) { _ in }
            session.update("design")
            session.step(1)
            let selected = session.selection
            try await wait { !session.searching }
            #expect(session.results.contains { $0.section == .indexed })
            #expect(session.selection == selected)
            session.update("design")
            session.update("unrelated")
            try await wait { !session.searching }
            #expect(!session.results.contains { $0.section == .indexed })
            try FileManager.default.removeItem(at: folder)
            #expect(try await matches("/design").isEmpty)
            _ = try await info.updateIndex(.paused(true))
            var exclusion = FolioIndexSettingsExclusion()
            exclusion.path = LocalFiles.path(of: subfolder.appending(path: "design10.txt"))
            _ = try await info.updateIndex(.addExclusion(exclusion))
            #expect(try await matches("design10.txt").isEmpty)
            session.cancel()
        }
    }

    private func wait(_ check: () -> Bool) async throws {
        for _ in 0..<200 {
            if check() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(check())
    }
}
