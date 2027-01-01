import Foundation
import Testing
@testable import Folio

@MainActor
struct BottomPanelTests {
    @Test func eitherToolCanOpenFirstAndClosingTheLastShellKeepsJobs() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let pane = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let panel = BottomPanel()
            defer { panel.closeAll() }
            panel.showsJobs = true
            #expect(panel.isVisible && panel.sessions.isEmpty)
            panel.toggle(in: layout)
            let session = try #require(panel.activeTerminal)
            #expect(panel.showsJobs && panel.terminalWidth(available: 1000) == 500)
            panel.resize(to: 600, available: 1000)
            panel.toggle(in: layout)
            #expect(panel.isVisible && panel.activeTerminal == nil)
            panel.showsJobs = false
            #expect(!panel.isVisible)
            panel.toggle(in: layout)
            #expect(panel.activeTerminal === session && !panel.showsJobs)
            panel.showsJobs = true
            #expect(panel.terminalWidth(available: 1000) == 600)
            panel.resize(to: 400, available: 1000)
            panel.showsJobs = false
            #expect(panel.isVisible && panel.activeTerminal === session)
            panel.showsJobs = true
            #expect(panel.terminalWidth(available: 1000) == 400)
            panel.close(session, in: layout)
            #expect(panel.sessions.isEmpty && panel.showsJobs && panel.isVisible)
            panel.showsJobs = false
            #expect(!panel.isVisible)
        }
    }

    @Test func windowSnapshotRemembersTheUsersSplitAcrossNarrowWidths() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, _ in
            let window = WindowSession()
            let pane = PaneState(browser: browser)
            let layout = window.workspace.layout
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let panel = window.bottomPanel
            defer { panel.closeAll() }
            panel.toggle(in: layout)
            panel.showsJobs = true
            panel.resize(to: 750, available: 1000)
            #expect(panel.terminalWidth(available: 400) == 240)
            #expect(panel.terminalWidth(available: 1000) == 750)
            panel.showsJobs = false
            panel.hide(in: layout)
            let data = try JSONEncoder().encode(window.snapshot)
            var saved = try JSONDecoder().decode(SavedWindow.self, from: data)
            let restored = WindowSession(space: window.space, saved: saved)
            #expect(!restored.bottomPanel.isVisible && restored.bottomPanel.sessions.isEmpty)
            #expect(restored.bottomPanel.terminalWidth(available: 1200) == 900)
            #expect(WindowSession().bottomPanel.divider.ratio == 0.5)
            saved.bottomPanelRatio = -1
            #expect(WindowSession(space: window.space, saved: saved).bottomPanel.divider.ratio == 0.5)
        }
    }
}
