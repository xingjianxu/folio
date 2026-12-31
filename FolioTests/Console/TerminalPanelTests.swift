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
            let panel = BottomPanel()
            defer { panel.closeAll() }
            panel.toggle(in: layout)
            let a = try #require(panel.activeTerminal)
            panel.start(in: layout)
            let b = try #require(panel.activeTerminal)
            #expect(layout.root.leaves.count == 1 && panel.sessions.count == 2)
            #expect(layout.targetPane == nil && layout.activePane === pane)
            try await wait(a) { a.prompt != nil && b.prompt != nil }
            #expect(a.id != b.id)
            a.screen.resize(cols: 60, rows: 12)
            b.screen.resize(cols: 90, rows: 21)
            // Only the executed commands produce the contiguous output markers.
            #expect(a.input(Data("echo Al''pha; stty size\n".utf8)))
            #expect(b.input(Data("echo Be''ta; stty size\n".utf8)))
            try await wait(a) { text(a).contains("12 60") && text(b).contains("21 90") }
            #expect(!text(a).contains("Beta") && !text(b).contains("Alpha"))
            panel.hide(in: layout)
            #expect(panel.activeTerminal == nil && panel.selected === b)
            panel.toggle(in: layout)
            #expect(panel.activeTerminal === b && panel.sessions.count == 2)
            panel.select(a)
            #expect(a.size.cols == 60 && a.size.rows == 12 && text(a).contains("Alpha"))
            #expect(b.size.cols == 90 && b.size.rows == 21 && text(b).contains("Beta"))
            panel.close(a, in: layout)
            try await wait(a) { if case .ended = a.state { true } else { false } }
            #expect(!a.input(Data([10])))
            #expect(panel.sessions.count == 1 && panel.activeTerminal === b)
            #expect(b.input(Data("exit 23\n".utf8)))
            try await wait(b) { b.state == .ended("已退出（23）") }
            panel.close(b, in: layout)
            #expect(panel.sessions.isEmpty && panel.tool == nil)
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
            try await wait(shell) { shell.prompt != nil }
            let id = shell.id
            let empty = NSRange(location: NSNotFound, length: 0)
            screen.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: empty)
            #expect(screen.hasMarkedText() && screen.markedRange().length == 2)
            #expect(screen.selectedRange().location == 2)
            screen.unmarkText()
            #expect(!screen.hasMarkedText())
            screen.insertText("echo ime:''", replacementRange: empty)
            screen.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: empty)
            screen.insertText(NSAttributedString(string: "中文"), replacementRange: empty)
            #expect(!screen.hasMarkedText())
            #expect(shell.input(Data("\n".utf8)))
            try await wait(shell) { text(shell).split(separator: "\n").contains("ime:中文") }
            #expect(!text(shell).contains("zhong"))
            #expect(shell.input(Data("stty -echo; printf 'spl''it=\\344'; read x; printf '\\270\\255'; exit 7\n".utf8)))
            try await wait(shell) { text(shell).contains("split=") }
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
            try await wait(shell) { shell.prompt != nil }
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
        let layout = workspace.layout
        let panel = BottomPanel()
        panel.start(in: layout)
        #expect(panel.sessions.isEmpty && panel.tool == nil)
        let legacy = layout.openTool(.shelf)
        let json = String(decoding: try JSONEncoder().encode(SavedWindow(workspace, spaceID: UUID())), as: UTF8.self)
            .replacingOccurrences(of: "\"shelf\"", with: "\"terminal\"")
        let restored = try JSONDecoder().decode(SavedWindow.self, from: Data(json.utf8)).restore().layout
        #expect(restored.root.leaves.count == 1 && restored.activePane.id == layout.activePane.id)
        #expect(!restored.root.leaves.contains { $0.id == legacy.id })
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
            let panel = BottomPanel()
            panel.start(in: layout)
            let shell = try #require(panel.activeTerminal)
            defer { shell.close() }
            @MainActor func sync() async { await shell.navigation.synchronize(shell, panel: panel, in: layout) }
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
            panel.hide(in: layout)
            panel.toggle(in: layout)
            panel.start(in: layout)
            #expect(panel.activeTerminal === shell && panel.sessions.count == 1)
            await sync()
            #expect(TerminalNavigation.target(shell, in: layout) == .unsupported)
            #expect(shell.navigation.status(shell, in: layout) != nil && shell.prompt == manual)
            shell.follow = .independent
            await sync()
            #expect(shell.prompt == manual)
            layout.activate(local)
            layout.createLinkGroup("组", tint: .green, for: local)
            shell.follow = .group(try #require(local.link.group?.id))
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
            let panel = BottomPanel()
            panel.start(in: layout)
            let shell = try #require(panel.activeTerminal)
            defer { shell.close() }
            @MainActor func sync() async { await shell.navigation.synchronize(shell, panel: panel, in: layout) }
            try await wait(shell) { shell.prompt?.directory.isEmpty == false }
            await sync()
            let first = try #require(shell.prompt)
            let item = try #require(browser.visibleItems.first { $0.name == name }?.resource)
            let files = TransferSources(sources: [.reference(try SavedResource(item))])
            let child = try #require(browser.visibleItems.first { $0.kind == .directory }?.destination)
            #expect(shell.input(Data("head -n 1 | tr a-z A-Z\n".utf8)))
            try await wait(shell) { shell.prompt?.directory.isEmpty == true }
            browser.navigate(to: child)
            await browser.loadPending()
            await sync()
            #expect(shell.navigation.status(shell, in: layout)?.contains("终端忙") == true)
            let ignored = try await shell.insert(files, at: first.prompt)
            #expect(!ignored && shell.prompt?.directory.isEmpty == true)
            #expect(shell.input(Data("only-me\n".utf8)))
            try await wait(shell) { shell.prompt?.directory == first.directory && text(shell).contains("ONLY-ME") }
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

extension TerminalPanelTests {
    @Test func closingWindowEndsOnlyItsSessionsAcrossSpaces() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let store = try WindowSessionStore(url: root.appending(path: "windows.json"))
            let id = UUID(), otherID = UUID()
            let first = store.open(id, multiple: true) { _ in }
            let other = store.open(otherID, multiple: true) { _ in }
            defer { first.bottomPanel.closeAll(); other.bottomPanel.closeAll() }
            let pane = PaneState(browser: browser)
            let layout = first.workspace.layout
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let panel = first.bottomPanel
            panel.height = 176
            panel.start(in: layout)
            let a = try #require(panel.activeTerminal)
            panel.start(in: layout)
            let b = try #require(panel.activeTerminal)
            other.bottomPanel.start(in: layout)
            let c = try #require(other.bottomPanel.activeTerminal)
            try await wait(a) { a.prompt != nil && b.prompt != nil && c.prompt != nil }
            let original = first.space
            first.workspace.activePane.addTab()
            #expect(first.bottomPanel.activeTerminal === b && first.bottomPanel.sessions.count == 2)
            try store.addSpace(SpaceConfiguration(name: "New"), activatingIn: first)
            #expect(first.bottomPanel.activeTerminal === b && first.bottomPanel.height == 176)
            panel.hide(in: first.workspace.layout)
            try store.activate(original.id, in: first)
            #expect(first.bottomPanel.tool == nil && first.bottomPanel.selected === b)
            let saved = try JSONDecoder().decode(SavedWindow.self, from: JSONEncoder().encode(first.snapshot))
            let reopened = WindowSession(space: original, saved: saved)
            #expect(reopened.bottomPanel.height == 176 && reopened.bottomPanel.sessions.isEmpty)
            #expect(other.bottomPanel.height == nil)
            store.close(id)
            try await wait(a) { a.state == .ended("已结束") && b.state == .ended("已结束") }
            #expect(panel.sessions.isEmpty && other.bottomPanel.activeTerminal === c)
            #expect(c.input(Data("echo st''ill-running\n".utf8)))
            try await wait(c) { text(c).contains("still-running") }
            store.close(otherID)
            try await wait(c) { c.state == .ended("已结束") }
        }
    }

    @Test func hiddenAndBackgroundSessionsIgnoreBrowserNavigation() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let pane = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let panel = BottomPanel()
            defer { panel.closeAll() }
            panel.start(in: layout)
            let first = try #require(panel.activeTerminal)
            try await wait(first) { first.prompt != nil }
            let original = first.prompt
            await first.navigation.synchronize(first, panel: panel, in: layout)
            panel.start(in: layout)
            let second = try #require(panel.activeTerminal)
            try await wait(second) { second.prompt != nil }
            let child = try #require(browser.visibleItems.first?.destination)
            browser.navigate(to: child)
            await browser.loadPending()
            await first.navigation.synchronize(first, panel: panel, in: layout)
            #expect(first.prompt == original)
            panel.hide(in: layout)
            let before = second.prompt
            await second.navigation.synchronize(second, panel: panel, in: layout)
            #expect(second.prompt == before)
            panel.toggle(in: layout)
            await second.navigation.synchronize(second, panel: panel, in: layout)
            try await wait(second) { second.prompt?.directory.suffix(10) == Data("/subfolder".utf8) }
            #expect(first.prompt == original)
        }
    }
}

extension TerminalPanelTests {
    @Test func zshLoginLoadsConfigurationAndKeepsEditingDuringNavigation() async throws {
        try await checkLogin("/bin/zsh")
    }

    nonisolated private static var fishPath: String? {
        [TerminalShell.accountPath, "/opt/homebrew/bin/fish", "/usr/local/bin/fish"]
            .compactMap { $0 }.first { $0.hasSuffix("/fish") && FileManager.default.isExecutableFile(atPath: $0) }
    }

    @Test(.enabled(if: TerminalPanelTests.fishPath != nil, "Requires fish"))
    func fishLoginLoadsConfigurationAndKeepsEditingDuringNavigation() async throws {
        try await checkLogin(try #require(Self.fishPath))
    }

    private func checkLogin(_ path: String) async throws {
        let name = #"中文 ' \\ $(touch injected).txt"#
        try await LocalBrowserFixture.withBrowser(files: [name]) { browser, folder in
            let home = folder.deletingLastPathComponent()
            var env = ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": "/bin/false"]
            func write(_ text: String, to file: String) throws {
                let url = home.appending(path: file)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
            let loginIsFish = path.hasSuffix("/fish")
            if loginIsFish {
                try write("""
                status is-login; and status is-interactive; and echo ok >> "$HOME/loaded"
                set -gx PATH "$HOME/bin" $PATH
                set -g value retained
                set -gx USER_MARKER fish
                alias marker 'test "$PATH[1]" = "$HOME/bin"; and echo ready-$USER_MARKER'
                function fish_prompt
                    printf 'Personal> '
                end
                cd "$HOME"
                """, to: ".config/fish/config.fish")
            } else {
                env["ZDOTDIR"] = home.appending(path: "custom").path
                try write("export USER_MARKER=z", to: "custom/.zshenv")
                try write("USER_MARKER+=s", to: "custom/.zprofile")
                try write("""
                USER_MARKER+=h
                export PATH="$HOME/bin:$PATH"
                alias marker='[[ $path[1] == "$HOME/bin" ]] && echo ready-$USER_MARKER'
                PS1='Personal> '
                cd "$HOME"
                """, to: "custom/.zshrc")
                try write("[[ -o login && -o interactive ]] && echo ok >> \"$HOME/loaded\"",
                          to: "custom/.zlogin")
            }
            let pane = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let panel = BottomPanel()
            defer { panel.closeAll() }
            panel.start(in: layout, login: TerminalShell(path: path, environment: env))
            let shell = try #require(panel.activeTerminal)
            @MainActor func sync() async { await shell.navigation.synchronize(shell, panel: panel, in: layout) }
            try await wait(shell) { shell.prompt != nil && text(shell).contains("Personal>") }
            #expect(try String(contentsOf: home.appending(path: "loaded"), encoding: .utf8) == "ok\n")
            await sync()
            try await wait(shell) { shell.prompt?.fromEdit == true }
            let start = try #require(shell.prompt)
            #expect(start.directory.suffix(6) == Data("/files".utf8))
            await sync()
            #expect(shell.input(Data("marker; echo shell=$SHELL\n".utf8)))
            try await wait(shell) { text(shell).contains("ready-" + URL(filePath: path).lastPathComponent)
                && text(shell).contains("shell=" + path) && shell.prompt?.directory == start.directory }
            if loginIsFish {
                let beforeCancel = try #require(shell.prompt)
                #expect(shell.input(Data("discard".utf8)))
                try await wait(shell) { text(shell).contains("discard") }
                #expect(shell.input(Data([3])))
                try await wait(shell) { (shell.prompt?.prompt ?? 0) > beforeCancel.prompt &&
                    shell.prompt?.directory == start.directory }
            }
            let item = try #require(browser.visibleItems.first { $0.name == name }?.resource)
            let files = TransferSources(sources: [.reference(try SavedResource(item))])
            let child = try #require(browser.visibleItems.first { $0.kind == .directory }?.destination)
            // Put the cursor between the two spaces. Navigation and insertion
            // must preserve both halves of the line without executing it.
            let line = "test -f  && test ! -e injected && echo QU''OTED"
            let cursor = [UInt8](repeating: 6, count: "test -f ".utf8.count)
            #expect(shell.input(Data(line.utf8) + [1] + cursor))
            try await wait(shell) { text(shell).contains("test -f") }
            browser.navigate(to: child)
            await browser.loadPending()
            await sync()
            try await wait(shell) { shell.prompt?.directory.suffix(10) == Data("/subfolder".utf8) }
            await sync()
            let prompt = try #require(shell.prompt)
            let inserted = try await shell.insert(files, at: prompt.prompt)
            #expect(inserted)
            try await wait(shell) { (shell.prompt?.prompt ?? 0) > prompt.prompt }
            #expect(!text(shell).contains("QUOTED"))
            #expect(shell.input(Data([10])))
            try await wait(shell) { text(shell).contains("QUOTED") && shell.prompt?.directory == prompt.directory }
            #expect(shell.input(Data("cd ..\n".utf8)))
            try await wait(shell) { shell.prompt?.directory == start.directory }
            await sync()
            #expect(browser.tabTitle == "files")
            #expect(shell.input(Data("head -n 1 > received\n".utf8)))
            try await wait(shell) { shell.prompt?.directory.isEmpty == true }
            browser.navigate(to: child)
            await browser.loadPending()
            await sync()
            #expect(!shell.edit(.insertion("unwanted")))
            #expect(shell.input(Data("just-me\n".utf8)))
            try await wait(shell) { shell.prompt?.directory == start.directory }
            await sync()
            try await wait(shell) { shell.prompt?.directory == prompt.directory }
            if loginIsFish {
                #expect(shell.input(Data("echo value-$value\n".utf8)))
                try await wait(shell) { text(shell).contains("value-retained") }
            }
            #expect(try Data(contentsOf: folder.appending(path: "received")) == Data("just-me\n".utf8))
        }
    }

    @Test func invalidLoginFallsBackAndUnlinkedShellStaysInteractive() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let context = try #require(browser.localFiles?.context)
            for path in ["/missing/folio-shell", "/bin/bash", "/bin/zsh"] {
                let home = folder.deletingLastPathComponent()
                let login = TerminalShell(path: path, environment: ["HOME": home.path, "PATH": "/bin:/usr/bin"])
                if path == "/bin/zsh" {
                    try "precmd_functions=()".write(to: home.appending(path: ".zshrc"),
                                                     atomically: true, encoding: .utf8)
                }
                let session = TerminalSession(number: 1, directory: context.initialLocation, context: context, login: login)
                defer { session.close() }
                session.connect()
                if path.hasPrefix("/missing") {
                    #expect(login.executable == "/bin/zsh" && login.notice != nil)
                    try await wait(session) { session.prompt != nil }
                } else {
                    try await wait(session) { session.linkUnavailable }
                    #expect(session.prompt == nil && !session.edit(.insertion("unwanted")))
                }
                #expect(session.input(Data("echo al''ive\n".utf8)))
                try await wait(session) { text(session).contains("alive") }
            }
        }
    }
}
