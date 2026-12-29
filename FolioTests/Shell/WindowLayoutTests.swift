import Testing
@testable import Folio

struct WindowLayoutTests {
    @Test func collapseOrder() {
        #expect(WindowLayout.Width(840) == .regular)
        #expect(WindowLayout.Width(839) == .compact)
        #expect(WindowLayout.Width(720) == .compact)
        #expect(!WindowLayout.Width(700).floatsSidebar)
        #expect(WindowLayout.Width(699).floatsSidebar)
        #expect(WindowLayout.Width(560) == .floatingSidebar)
        #expect(WindowLayout.Width(559) == .focusedPane)
    }

    @Test func automaticDismissalKeepsWorkspacePreferencesAndManualCloseWins() {
        let first = WorkspaceState()
        let second = WorkspaceState()
        var layout = WindowLayout()
        layout.resize(to: .regular)
        layout.setInspector(true, for: first)
        layout.setInspector(true, for: second)
        layout.resize(to: .compact)
        layout.setInspector(false, for: first)
        #expect(first.isInspectorPresented)
        #expect(!layout.showsInspector(for: first))
        layout.setInspector(true, for: second)
        #expect(layout.showsInspector(for: second))
        #expect(!layout.showsInspector(for: first))
        layout.setInspector(false, for: second)
        layout.resize(to: .focusedPane)
        layout.resize(to: .regular)
        #expect(layout.showsInspector(for: first))
        #expect(!layout.showsInspector(for: second))
    }
}
