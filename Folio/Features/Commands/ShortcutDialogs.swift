import SwiftUI

extension FocusedValues {
    @Entry var shortcutContext: CommandContext?
}

@MainActor
struct ShortcutRequest: Identifiable {
    let id = UUID()
    let action: WindowAction
    private let paneID: UUID
    private let tabID: UUID
    private let selection: Set<BrowserItem.ID>
    private let location: BrowserLocation?
    let name: String
    let closesWindow: Bool

    init(action: WindowAction, pane: PaneState) {
        self.action = action
        paneID = pane.id
        tabID = pane.selectedTab.id
        selection = pane.browser.selectedIDs
        location = pane.browser.currentLocation
        name = pane.browser.tabTitle ?? "当前位置"
        closesWindow = action == .closeTab && pane.tabs.count == 1
    }

    func current(in context: CommandContext) -> PaneState? {
        guard let pane = context.layout?.activePane, pane.id == paneID, pane.selectedTab.id == tabID,
              pane.browser === context.browser, context.window?.session.workspace.layout === context.layout
        else { return nil }
        if action.acceptsTarget, pane.browser.currentLocation != location || pane.browser.selectedIDs != selection { return nil }
        return pane
    }

    func confirm(in context: CommandContext) {
        guard action == .closeTab, let pane = current(in: context),
              closesWindow == (pane.tabs.count == 1),
              let layout = context.layout, let window = context.window else { return }
        layout.closeTab(pane.selectedTab, in: pane, confirmingPinned: true) { window.present(.closeWindow) }
    }
}

struct ShortcutDialogs: ViewModifier {
    @Binding var request: ShortcutRequest?
    let context: CommandContext
    @State private var name = ""
    @State private var query = ""

    private func presented(_ action: WindowAction) -> Binding<Bool> {
        Binding(get: { request?.action == action }, set: { if !$0 { request = nil } })
    }

    func body(content: Content) -> some View {
        content
            .alert("关闭固定标签页“\(request?.name ?? "")”？", isPresented: presented(.closeTab), presenting: request) { item in
                Button("取消", role: .cancel) {}
                Button("关闭", role: .destructive) {
                    if item.closesWindow {
                        // AppKit must finish dismissing the alert before it can close its window.
                        DispatchQueue.main.async { item.confirm(in: context) }
                    } else {
                        item.confirm(in: context)
                    }
                }
            } message: { item in
                if item.closesWindow { Text("关闭最后一个标签页也会关闭当前窗口。") }
            }
            .alert("新建标签页组", isPresented: presented(.createGroup), presenting: request) { item in
                TextField("名称", text: $name)
                Button("取消", role: .cancel) { name = "" }
                Button("创建") {
                    if let pane = item.current(in: context) { pane.createGroup(named: name, for: pane.selectedTab.id) }
                    name = ""
                }.disabled(item.current(in: context)?.availableGroupName(name) == nil)
            }
            .sheet(isPresented: presented(.newLink)) {
                if let layout = context.layout, let pane = request?.current(in: context) {
                    NewLinkGroup(layout: layout, pane: pane)
                }
            }
            .sheet(item: Binding(get: { request?.action.acceptsTarget == true ? request : nil },
                                 set: { request = $0 }), onDismiss: { query = "" }) { item in
                let choices = (context.window?.targets(item.action, in: context) ?? []).filter {
                    query.isEmpty || $0.title.localizedStandardContains(query)
                }
                VStack(alignment: .leading) {
                    Text(item.action.title).font(.headline)
                    TextField("搜索目标", text: $query)
                    List(choices) { choice in
                        Button(choice.title) {
                            request = nil
                            guard item.current(in: context) != nil else { return }
                            BrowserCommand.window(item.action, choice.id).perform(in: context)
                        }
                    }
                    .overlay { if choices.isEmpty { Text("当前没有可用目标").foregroundStyle(.secondary) } }
                    Button("取消") { request = nil }.keyboardShortcut(.cancelAction)
                }
                .padding().frame(width: 400, height: 340)
            }
    }
}
