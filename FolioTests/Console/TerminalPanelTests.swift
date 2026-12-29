import AppKit
import Testing
@testable import Folio

@MainActor
struct TerminalPanelTests {
    private func wait(_ shell: TerminalSession, sourceLocation: SourceLocation = #_sourceLocation,
                      for condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(condition(), "状态 \(shell.state) 输出 \(text(shell))", sourceLocation: sourceLocation)
    }

    private func text(_ session: TerminalSession) -> String {
        session.screen.accessibilityValue() as? String ?? ""
    }

    @Test func independentDisplaysKeepSizesAndOutputThroughCollapseAndClose() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let pane = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let sessions = layout.terminals
            sessions.start(in: layout, from: pane)
            sessions.start(in: layout, from: pane)
            let panels = layout.root.leaves.compactMap { leaf -> ToolPane? in
                if case .tool(let tool) = leaf { return tool }
                return nil
            }
            try #require(panels.count == 2)
            let a = try #require(sessions.current(in: panels[0]))
            let b = try #require(sessions.current(in: panels[1]))
            #expect(layout.targetPane == nil && layout.activePane === pane)
            #expect(sessions.hidden(in: layout).isEmpty)
            try await wait(a) { a.state == .running && b.state == .running }
            #expect(a.id != b.id)
            a.screen.resize(cols: 60, rows: 12)
            b.screen.resize(cols: 90, rows: 21)
            #expect(a.input(Data("echo Alpha; stty size\n".utf8)))
            #expect(b.input(Data("echo Beta; stty size\n".utf8)))
            try await wait(a) { text(a).contains("12 60") && text(b).contains("21 90") }
            #expect(!text(a).contains("Beta") && !text(b).contains("Alpha"))
            layout.closeTool(panels[0])
            #expect(sessions.hidden(in: layout).map(\.id) == [a.id])
            sessions.select(a, in: panels[1])
            #expect(a.size.cols == 60 && a.size.rows == 12 && text(a).contains("Alpha"))
            #expect(b.size.cols == 90 && b.size.rows == 21 && text(b).contains("Beta"))
            a.close()
            try await wait(a) { if case .ended = a.state { true } else { false } }
            #expect(!a.input(Data([10])))
            sessions.remove(a)
            sessions.select(b, in: panels[1])
            #expect(b.input(Data("exit 23\n".utf8)))
            try await wait(b) { b.state == .ended("已退出（23）") }
            #expect(browser.filterQuery.isEmpty)
        }
    }

    @Test func compositionCommitsOnceAndDecoderSurvivesSplitCharacters() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let context = try #require(browser.localFiles?.context)
            let directory = context.initialLocation
            let shell = TerminalSession(number: 1, directory: directory, context: context)
            let screen = shell.screen
            #expect(!shell.input(Data([10])))
            shell.connect()
            try await wait(shell) { shell.state == .running }
            let id = shell.id
            let empty = NSRange(location: NSNotFound, length: 0)
            screen.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: empty)
            #expect(screen.hasMarkedText() && screen.markedRange().length == 2)
            #expect(screen.selectedRange().location == 2)
            screen.unmarkText()
            #expect(!screen.hasMarkedText())
            screen.insertText("echo ", replacementRange: empty)
            screen.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: empty)
            screen.insertText(NSAttributedString(string: "中文"), replacementRange: empty)
            #expect(!screen.hasMarkedText())
            #expect(shell.input(Data("\n".utf8)))
            try await wait(shell) { text(shell).contains("中文") }
            #expect(!text(shell).contains("zhong"))
            #expect(shell.input(Data("stty -echo; printf 'split=\\344'; read x; printf '\\270\\255'; exit 7\n".utf8)))
            try await wait(shell) { text(shell).components(separatedBy: "split=").count == 3 }
            #expect(shell.id == id)
            #expect(shell.input(Data([10])))
            try await wait(shell) { shell.state == .ended("已退出（7）") }
            #expect(text(shell).contains("split=中"))
        }
    }

    @Test func aLongPasteSpansInputFramesWithoutTruncation() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let context = try #require(browser.localFiles?.context)
            let directory = context.initialLocation
            let shell = TerminalSession(number: 1, directory: directory, context: context)
            shell.connect()
            try await wait(shell) { shell.state == .running }
            #expect(!shell.input(Data(repeating: 65, count: 4 * 1024 * 1024 + 1)))
            let program = "stty -echo -icanon; echo REA''DY; head -c 65539 | wc -c; exit 0\n"
            #expect(shell.input(Data(program.utf8)))
            try await wait(shell) { text(shell).contains("READY") }
            #expect(shell.input(Data(repeating: 65, count: 65540).dropFirst()))
            try await wait(shell) { shell.state == .ended("已退出（0）") }
            #expect(text(shell).components(separatedBy: "65539").count == 3)
        }
    }

    @Test func zeroSizeDuringReparentingDoesNotTruncateThePrompt() {
        let context = FolioContext(dataDirectory: .temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let session = TerminalSession(number: 1, directory: FolioLocation(), context: context)
        let host = NativeTerminal.Host(frame: NSRect(x: 0, y: 0, width: 540, height: 180))
        host.addSubview(session.screen)
        host.layoutSubtreeIfNeeded()
        session.screen.feed(text: "ready$ ")
        let size = session.size
        host.setFrameSize(.zero)
        host.layoutSubtreeIfNeeded()
        #expect(session.size == size)
        host.setFrameSize(NSSize(width: 540, height: 180))
        host.layoutSubtreeIfNeeded()
        session.screen.feed(text: "pwd")
        #expect(text(session).contains("ready$ pwd"))
    }

    @Test func rejectsSamplesAndInvalidDirectoriesAndNeverRestoresAShellFromLayoutData() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        layout.terminals.start(in: layout, from: layout.activePane)
        #expect(layout.terminals.all.isEmpty)
        let panel = layout.openTool(.terminal)
        let data = try JSONEncoder().encode(SavedWindow(workspace, spaceID: UUID()))
        let restored = try JSONDecoder().decode(SavedWindow.self, from: data).restore().selectedTab.layout
        #expect(restored.root.leaves.last?.id == panel.id)
        #expect(restored.terminals.all.isEmpty)
        let context = FolioContext(dataDirectory: .temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let session = TerminalSession(number: 1, directory: FolioLocation(), context: context)
        session.connect()
        #expect(session.state == .ended(DirectoryFailure(.unsupported).message))
        #expect(!session.input(Data([10])))
    }
}

extension TerminalPanelTests {
    private struct VirtualSource: BrowserDirectorySource {
        func directory(at location: BrowserLocation) throws -> BrowserDirectory {
            BrowserDirectory(location: location, name: "集合", items: [])
        }
    }

    @Test func linkedNavigationConsumesEachVisitOnceAndPausesAtVirtualOrIndependentPanes() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let root = try #require(browser.currentLocation)
            let child = try #require(browser.visibleItems.first?.destination)
            var collection = try #require(root.fileLocation)
            collection.address.virtual.kind = .collection
            collection.address.virtual.key = "test"
            let virtual = PaneState(browser: BrowserState(source: VirtualSource(), initialLocation: BrowserLocation(collection)))
            let local = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.split(PaneDivider(axis: .horizontal),
                                  first: .leaf(.browser(local)), second: .leaf(.browser(virtual))),
                           active: local.id, target: virtual.id, lockedTargetID: virtual.id)
            let tool = layout.openTool(.terminal)
            layout.terminals.start(in: layout, from: local, panel: tool)
            let shell = try #require(layout.terminals.current(in: tool))
            defer { shell.close() }
            @MainActor func sync() async { await shell.navigation.synchronize(shell, tool: tool, in: layout) }
            try await wait(shell) { shell.prompt?.directory.isEmpty == false }
            let start = try #require(shell.prompt)
            await sync()
            browser.navigate(to: child)
            await browser.loadPending()
            await sync()
            let physical = start.directory + Data("/subfolder".utf8)
            try await wait(shell) { shell.prompt?.directory == physical }
            let updated = try #require(shell.prompt)
            #expect(updated.fromEdit && updated.prompt == start.prompt + 1)
            await sync()
            let original = browser.subscriptionID
            await sync()
            #expect(shell.prompt == updated && browser.subscriptionID == original)
            #expect(shell.input(Data("cd ..\n".utf8)))
            try await wait(shell) { shell.prompt?.directory == start.directory }
            await sync()
            let after = browser.subscriptionID
            let manual = shell.prompt
            await sync()
            #expect(browser.subscriptionID == after && after != original && shell.prompt == manual)
            #expect(browser.tabTitle == "files")
            #expect(browser.goBack())
            await browser.loadPending()
            #expect(browser.currentLocation == child)
            layout.activate(virtual)
            await sync()
            #expect(TerminalNavigation.target(shell, tool: tool, in: layout) == .unsupported)
            #expect(shell.navigation.status(shell, tool: tool, in: layout) != nil && shell.prompt == manual)
            tool.setFollow(.independent, in: layout, jobs: [])
            await sync()
            #expect(shell.prompt == manual)
            layout.activate(local)
            layout.createLinkGroup("组", tint: .green, for: local)
            tool.setFollow(.group(try #require(local.link.group?.id)), in: layout, jobs: [])
            await sync()
            try await wait(shell) { shell.prompt?.directory == updated.directory }
            #expect(layout.lockedTargetID == virtual.id)
        }
    }

    @Test func busySessionPreservesStdinThenUsesLatestDestinationAndInsertsQuotedPaths() async throws {
        let name = "中文 ' $(touch injected).txt"
        try await LocalBrowserFixture.withBrowser(files: [name]) { browser, _ in
            let pane = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let tool = layout.openTool(.terminal)
            layout.terminals.start(in: layout, from: pane, panel: tool)
            let shell = try #require(layout.terminals.current(in: tool))
            defer { shell.close() }
            @MainActor func sync() async { await shell.navigation.synchronize(shell, tool: tool, in: layout) }
            try await wait(shell) { shell.prompt?.directory.isEmpty == false }
            await sync()
            let first = try #require(shell.prompt)
            let item = try #require(browser.visibleItems.first { $0.name == name }?.resource)
            let files = TransferSources(sources: [.reference(try SavedResource(item))])
            let child = try #require(browser.visibleItems.first { $0.kind == .directory }?.destination)
            #expect(shell.input(Data("head -n 1\n".utf8)))
            try await wait(shell) { shell.prompt?.directory.isEmpty == true }
            browser.navigate(to: child)
            await browser.loadPending()
            await sync()
            #expect(shell.navigation.status(shell, tool: tool, in: layout)?.contains("终端忙") == true)
            let ignored = try await shell.insert(files, at: first.prompt)
            #expect(!ignored && shell.prompt?.directory.isEmpty == true)
            #expect(shell.input(Data("only-me\n".utf8)))
            try await wait(shell) { shell.prompt?.directory == first.directory && text(shell).contains("only-me") }
            await sync()
            try await wait(shell) { shell.prompt?.fromEdit == true }
            let prompt = try #require(shell.prompt)
            #expect(prompt.directory.suffix(10) == Data("/subfolder".utf8))
            #expect(shell.input(Data("test -f ".utf8)))
            let inserted = try await shell.insert(files, at: prompt.prompt)
            #expect(inserted)
            try await wait(shell) { (shell.prompt?.prompt ?? 0) > prompt.prompt }
            #expect(shell.input(Data(" && test ! -e injected && echo OU''TPUT\n".utf8)))
            try await wait(shell) { text(shell).contains("OUTPUT") }
        }
    }
}
