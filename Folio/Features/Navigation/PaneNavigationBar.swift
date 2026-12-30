import SwiftUI

/// A window has one keyboard editor. Each pane supplies its own selected tab and history.
struct PaneNavigation {
    let space: UUID
    let context: CommandContext
    @Binding var edit: PathEdit?
}

extension EnvironmentValues {
    @Entry var paneNavigation: PaneNavigation?
}

struct PaneNavigationBar: View {
    let pane: PaneState
    let layout: PaneLayout
    let navigation: PaneNavigation
    let compact: Bool

    var body: some View {
        let path = SpringNavigation.shared.path(in: pane)
        VStack(spacing: 0) {
            row(for: path)
            Divider()
                .overlay(alignment: .top) {
                    if let edit = navigation.edit, edit.browser === path {
                        PathSuggestions(edit: edit) {
                            navigation.edit = nil
                            path.listFocusRequest = UUID()
                        }
                    }
                }
        }
    }

    private func row(for path: BrowserState) -> some View {
        let scope = ToolbarStore.Scope(space: navigation.space, pane: pane.id)
        let toolbar = ToolbarStore.shared.resolved(scope)
        let entries = toolbar?.navigationEntries ?? ToolbarLayout.defaultNavigation
        let mode = (toolbar?.mode ?? .automatic).resolved(SettingsStore.shared.active)
        // The window context rejects commands for an inactive pane. Resolve its own history
        // before the click, then activate it even for keyboard and accessibility actions.
        let context = navigation.context.browser === pane.browser
            ? navigation.context : CommandContext(browser: pane.browser)
        let controls = entries.map { $0.control(in: context) }.filter { !$0.actions.isEmpty }
        let buttons = ToolbarButtons(context: context, isInspectorPresented: .constant(false),
                                     activate: { layout.activate(pane) })
        return HStack(spacing: 4) {
            if !controls.isEmpty {
                ViewThatFits(in: .horizontal) {
                    if mode != .icons && !compact {
                        HStack {
                            ForEach(controls) { buttons.item($0, mode: mode) }
                        }
                    }
                    HStack(spacing: 0) {
                        ForEach(controls) { control in
                            buttons.item(control, mode: .icons, iconWidth: compact ? 22 : 28)
                        }
                    }
                    Menu("导航", systemImage: "arrow.left.arrow.right") {
                        ForEach(controls) { buttons.item($0, mode: .both) }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 24)
                }
                .buttonStyle(.borderless)
                .font(.system(size: compact ? 13 : 15))
                .lineLimit(1)
            }
            BreadcrumbBar(browser: path, edit: editBinding(for: path))
                .id(ObjectIdentifier(path))
                .frame(minWidth: 84)
        }
        .padding(.horizontal, compact ? 4 : 8)
        .padding(.vertical, 4)
    }

    private func editBinding(for browser: BrowserState) -> Binding<PathEdit?> {
        Binding {
            navigation.edit?.browser === browser ? navigation.edit : nil
        } set: { edit in
            if let edit {
                guard pane.browser === browser else { return }
                layout.activate(pane)
                navigation.edit = edit
            } else if navigation.edit?.browser === browser {
                navigation.edit = nil
            }
        }
    }
}
