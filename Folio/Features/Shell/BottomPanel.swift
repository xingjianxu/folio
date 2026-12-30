import SwiftUI

/// Window-owned. Changing the workspace replaces its pane trees, never this panel.
@MainActor @Observable
final class BottomPanel {
    enum Tool { case terminal }
    private(set) var tool: Tool?
    var height: CGFloat?
    private(set) var sessions: [TerminalSession] = []
    private(set) var selected: TerminalSession?
    private var nextNumber = 1

    var activeTerminal: TerminalSession? { tool == .terminal ? selected : nil }

    func canStart(in layout: PaneLayout) -> Bool {
        let pane = layout.activePane
        guard pane.browser.archive == nil, layout.canLink(pane),
              let context = pane.browser.localFiles?.context else { return false }
        return context.source == pane.browser.currentLocation?.fileLocation?.source
    }

    func toggle(in layout: PaneLayout) {
        if tool == .terminal {
            hide(in: layout)
        } else if let selected {
            select(selected)
        } else {
            start(in: layout)
        }
    }

    func hide(in layout: PaneLayout) {
        guard tool != nil else { return }
        tool = nil
        layout.activePane.browser.listFocusRequest = UUID()
    }

    func start(in layout: PaneLayout, login: TerminalShell = .current) {
        let browser = layout.activePane.browser
        guard canStart(in: layout), let context = browser.localFiles?.context,
              let directory = browser.currentLocation?.fileLocation else { return }
        let session = TerminalSession(number: nextNumber, directory: directory, context: context, login: login)
        nextNumber += 1
        sessions.append(session)
        select(session)
        session.connect()
    }

    func select(_ session: TerminalSession) {
        guard sessions.contains(where: { $0 === session }) else { return }
        selected = session
        tool = .terminal
    }

    func close(_ session: TerminalSession, in layout: PaneLayout) {
        guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
        sessions.remove(at: index).close()
        guard session === selected else { return }
        selected = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)]
        if selected == nil { hide(in: layout) }
    }

    func closeAll() {
        sessions.forEach { $0.close() }
        sessions.removeAll()
        selected = nil
        tool = nil
    }
}

struct BottomPanelContent: View {
    let panel: BottomPanel
    let layout: PaneLayout

    var body: some View {
        switch panel.tool {
        case .terminal:
            if let session = panel.activeTerminal {
                TerminalPanel(panel: panel, layout: layout, session: session)
                    .modifier(FolioThemeModifier())
            }
        case nil: EmptyView()
        }
    }
}
