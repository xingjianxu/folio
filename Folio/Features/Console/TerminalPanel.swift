import SwiftUI

struct TerminalPanel: View {
    let panel: BottomPanel
    let layout: PaneLayout
    @Bindable var session: TerminalSession

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                tabs
                Button("新建终端会话", systemImage: "plus") { panel.start(in: layout) }
                    .disabled(!panel.canStart(in: layout))
                    .help(SettingsStore.shared.active.hint("新建终端会话", for: .window(.newTerminal)))
                    .accessibilityIdentifier("newTerminal")
                Spacer(minLength: 0)
                ToolFollowMenu(requiresSource: false, layout: layout, mode: $session.follow)
                Button("收起终端", systemImage: "chevron.down") { panel.hide(in: layout) }
                    .help("收起终端，保留会话")
                    .accessibilityIdentifier("collapseTerminal")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(.bar)
            Divider()
            NativeTerminal(session: session)
                .id(session.id)
                .focusedValue(\.browserCommandFocus, .terminal)
            switch session.state {
            case .running:
                if let status = session.navigation.status(session, in: layout) {
                    Text(status).accessibilityIdentifier("terminalLinkStatus")
                }
            case .starting: Text("正在启动…")
            case .closing: Text("正在结束…")
            case .ended(let reason):
                Text(reason).accessibilityIdentifier("terminalEnded")
            }
        }
        .font(.callout)
        .task(id: TerminalNavigation.update(session, in: layout)) {
            await session.navigation.synchronize(session, panel: panel, in: layout)
        }
    }

    private var tabs: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(panel.sessions) { item in
                        let current = session === item
                        HStack(spacing: 5) {
                            Button("终端 \(item.number)") {
                                panel.select(item)
                                if current { item.screen.window?.makeFirstResponder(item.screen) }
                            }
                            .accessibilityAddTraits(current ? .isSelected : [])
                            .accessibilityIdentifier("terminalTab-\(item.number)")
                            Button {
                                panel.close(item, in: layout)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption)
                                    .frame(width: 18, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("关闭终端 \(item.number)")
                            .help("关闭终端 \(item.number) 并结束会话")
                            .accessibilityIdentifier("closeTerminal-\(item.number)")
                        }
                        .fixedSize()
                        .padding(.leading, 8)
                        .padding(.trailing, 3)
                        .frame(height: 24)
                        .background(.primary.opacity(current ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 5))
                        .id(item.id)
                    }
                }
            }
            .onChange(of: session.id, initial: true) { reader.scrollTo(session.id) }
        }
    }
}
