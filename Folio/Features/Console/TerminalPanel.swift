import SwiftUI

@MainActor @Observable
final class TerminalSessions {
    static let shared = TerminalSessions()
    var hasRunningShells: Bool { all.contains { $0.state == .starting || $0.state == .running || $0.state == .closing } }
    func closeAll() { all.forEach { $0.close() } }
    private(set) var all: [TerminalSession] = []
    private var nextNumber = 1

    func current(in tool: ToolPane) -> TerminalSession? {
        all.first { $0.panel == tool.id }
    }

    func hidden(in layout: PaneLayout) -> [TerminalSession] {
        let visible = Set(layout.root.leaves.map(\.id))
        return all.filter { session in session.panel.map(visible.contains) != true }
    }

    func select(_ session: TerminalSession, in tool: ToolPane) {
        current(in: tool)?.panel = nil
        session.panel = tool.id
    }

    func remove(_ session: TerminalSession) {
        guard case .ended = session.state else { return }
        all.removeAll { $0 === session }
    }

    func canStart(in layout: PaneLayout, from pane: PaneState) -> Bool {
        let context = pane.browser.localFiles?.context
        return layout.canLink(pane) && context != nil &&
            context?.source == pane.browser.currentLocation?.fileLocation?.source
    }

    func start(in layout: PaneLayout, from pane: PaneState, panel: ToolPane? = nil) {
        guard canStart(in: layout, from: pane), let context = pane.browser.localFiles?.context,
              let directory = pane.browser.currentLocation?.fileLocation else { return }
        let session = TerminalSession(number: nextNumber, directory: directory, context: context)
        nextNumber += 1
        all.append(session)
        select(session, in: panel ?? layout.openTool(.terminal))
        session.connect()
    }
}

struct TerminalCommands: View {
    let layout: PaneLayout
    let pane: PaneState

    var body: some View {
        let terminals = layout.terminals
        Button("新建终端面板") { terminals.start(in: layout, from: pane) }
            .disabled(!terminals.canStart(in: layout, from: pane))
        ForEach(terminals.hidden(in: layout)) { session in
            Button("恢复终端 \(session.number)") {
                terminals.select(session, in: layout.openTool(.terminal))
            }
        }
    }
}

struct TerminalSessionMenu: View {
    let tool: ToolPane
    let layout: PaneLayout

    var body: some View {
        let terminals = layout.terminals
        let current = terminals.current(in: tool)
        let pane = tool.source(in: layout) ?? layout.activePane
        Menu {
            Button("新建会话") { terminals.start(in: layout, from: pane, panel: tool) }
                .disabled(!terminals.canStart(in: layout, from: pane))
            ForEach(terminals.hidden(in: layout)) { session in
                Button("切换到终端 \(session.number)") {
                    terminals.select(session, in: tool)
                }
            }
            if let current {
                Divider()
                switch current.state {
                case .ended:
                    Button("移除此会话") { terminals.remove(current) }
                case .running:
                    Button("结束此会话", role: .destructive) { current.close() }
                default:
                    EmptyView()
                }
            }
        } label: {
            Text(current.map { "终端 \($0.number)" } ?? "终端")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("管理终端会话")
        .accessibilityIdentifier("terminalSessions")
        if let current, let status = current.navigation.status(current, tool: tool, in: layout) {
            Text(status)
                .foregroundStyle(.secondary)
                .font(.caption)
                .accessibilityIdentifier("terminalLinkStatus")
        }
    }
}

struct TerminalPanel: View {
    let tool: ToolPane
    let layout: PaneLayout

    var body: some View {
        let terminals = layout.terminals
        if let session = terminals.current(in: tool) {
            VStack(spacing: 0) {
                #if os(macOS)
                NativeTerminal(session: session)
                    .id(session.id)
                    .focusedValue(\.browserCommandFocus, .terminal)
                #endif
                switch session.state {
                case .running: EmptyView()
                case .starting: Text("正在启动…")
                case .closing: Text("正在结束…")
                case .ended(let reason):
                    Text(reason).accessibilityIdentifier("terminalEnded")
                }
            }
            .font(.callout)
            .task(id: TerminalNavigation.update(session, tool: tool, in: layout)) {
                await session.navigation.synchronize(session, tool: tool, in: layout)
            }
        } else {
            // Restoring a layout is never consent to launch a new shell.
            let source = tool.source(in: layout) ?? layout.activePane
            Button("新建会话") { terminals.start(in: layout, from: source, panel: tool) }
                .disabled(!terminals.canStart(in: layout, from: source))
        }
    }
}
