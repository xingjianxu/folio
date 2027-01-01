import SwiftUI

/// Window-owned. Changing the workspace replaces its pane trees, never this panel.
@MainActor @Observable
final class BottomPanel {
    private(set) var showsTerminal = false
    var showsJobs = false
    var isVisible: Bool { showsTerminal || showsJobs }
    private(set) var divider: PaneDivider
    var height: CGFloat?
    private(set) var sessions: [TerminalSession] = []
    private(set) var selected: TerminalSession?
    private var nextNumber = 1

    var activeTerminal: TerminalSession? { showsTerminal ? selected : nil }

    init(ratio: CGFloat? = nil) {
        divider = PaneDivider(axis: .horizontal, ratio: ratio ?? 0.5)
    }

    private func minimumWidth(available: CGFloat) -> CGFloat {
        min(210, available * 0.4)
    }

    // Clamp the visible widths only. Window resizing must not replace the user's split.
    func terminalWidth(available: CGFloat) -> CGFloat {
        let minimum = CGSize(width: minimumWidth(available: available), height: 0)
        return divider.length(available: available, first: minimum, second: minimum)
    }

    func resize(to position: CGFloat, available: CGFloat) {
        guard showsTerminal, showsJobs, available > 0 else { return }
        let minimum = minimumWidth(available: available)
        divider.ratio = min(max(minimum, position), available - minimum) / available
    }

    func canStart(in layout: PaneLayout) -> Bool {
        let pane = layout.activePane
        guard pane.browser.archive == nil, layout.canLink(pane),
              let context = pane.browser.localFiles?.context else { return false }
        return context.source == pane.browser.currentLocation?.fileLocation?.source
    }

    func toggle(in layout: PaneLayout) {
        if showsTerminal {
            hide(in: layout)
        } else if let selected {
            select(selected)
        } else {
            start(in: layout)
        }
    }

    func hide(in layout: PaneLayout) {
        guard showsTerminal else { return }
        showsTerminal = false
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
        showsTerminal = true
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
        showsTerminal = false
        showsJobs = false
    }
}

struct BottomPanelContent: View {
    let panel: BottomPanel
    let layout: PaneLayout
    let jobs: JobMonitor

    var body: some View {
        GeometryReader { geometry in
            let split = panel.showsTerminal && panel.showsJobs
            let available = max(0, geometry.size.width - 1)
            let width = panel.terminalWidth(available: available)
            // Keep the terminal host in the same position in the view tree while jobs toggle.
            HStack(spacing: 0) {
                if let session = panel.activeTerminal {
                    TerminalPanel(panel: panel, layout: layout, session: session)
                        .frame(width: split ? width : geometry.size.width)
                        .clipped()
                }
                if split { Rectangle().fill(.separator).frame(width: 1) }
                if panel.showsJobs {
                    JobPanel(monitor: jobs, collapse: { panel.showsJobs = false })
                        .frame(width: split ? available - width : geometry.size.width)
                        .clipped()
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("jobDock")
                        .task(id: jobs.subscriptionGeneration) {
                            if jobs.errorMessage == nil { await jobs.refresh() }
                        }
                }
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                if split, available > 0 {
                    handle(width: width, available: available).offset(x: width - 5)
                }
            }
            .coordinateSpace(name: panel.divider.id)
        }
        .modifier(FolioThemeModifier())
    }

    private func handle(width: CGFloat, available: CGFloat) -> some View {
        Color.clear.frame(width: 11)
            .overlay { Capsule().fill(.secondary).frame(width: 4, height: 28) }
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .named(panel.divider.id)).onChanged { drag in
                panel.resize(to: drag.location.x, available: available)
            })
            .onTapGesture(count: 2) { panel.resize(to: available / 2, available: available) }
            .help("拖动调整宽度，双击均分")
            .accessibilityElement()
            .accessibilityIdentifier("bottomPanelDivider")
            .accessibilityLabel("终端宽度")
            .accessibilityValue(Double(width / available).formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 0.05 : -0.05
                panel.resize(to: width + step * available, available: available)
            }
    }
}
