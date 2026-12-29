import SwiftUI

struct MainWindowShell: View {
    @State private var session: WindowSession?
    @State private var spaces: SpaceSwitcher?
    @State private var commandFocus = BrowserCommandFocus.browser
    @State private var pathEdit: PathEdit?
    @State private var editingToolbar = false
    @State private var expandsTaskTabs = false
    @State private var savingLayout = false
    @State private var removingLayout: LayoutPreset?
    #if os(macOS)
    @Environment(\.tabWindow) private var window
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var tree = DirectoryTree()
    @State private var layout = WindowLayout()
    @State private var windowWidth: CGFloat = 720
    @State private var sidebarWidth: CGFloat = 168
    @State private var tags = TagSession.shared
    @State private var collections = CollectionNavigator()
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var showsSidebarPopover = false
    @State private var commands = CommandPresentation()
    @State private var favorites = FavoritePresentation()
    @State private var request: ShortcutRequest?

    var body: some View {
        Group {
            if let session { content(session) } else { ProgressView() }
        }
        .modifier(FolioThemeModifier())
        .onReceive(NotificationCenter.default.publisher(for: .folioEditSaved)) { notification in
            guard let workspace = session?.workspace, let edit = notification.object as? FolioJobItemResult else { return }
            for tab in workspace.tabs {
                for case .tool(let pane) in tab.layout.root.leaves { pane.refreshPreview(after: edit) }
            }
        }
        .onAppear {
            guard session == nil else { return }
            #if os(macOS)
            if let window, let store = WindowSessionStore.shared {
                let opened = store.open(window.id, multiple: window.policy.allowsMultiple) { id in
                    openWindow(id: MainWindowScene.id, value: id)
                }
                commands.shelf = ShelfStore.shared.map { ShelfSession(store: $0, window: opened) }
                session = opened
                spaces = SpaceSwitcher(store: store, session: opened)
                return
            }
            #endif
            session = WindowSession()
        }
        .onDisappear {
            // A window without a persistent store still owns its shell processes.
            if WindowSessionStore.shared == nil { session?.bottomPanel.closeAll() }
        }
    }

    private func content(_ session: WindowSession) -> some View {
        let workspace = session.workspace
        let jobs = session.jobs
        @Bindable var commands = commands
        let task = workspace.selectedTab
        let context = makeContext(session, task: task)
        let scope = ToolbarStore.Scope(space: session.space.id, pane: task.activePane.id)
        let presented = layout.showsInspector(for: task)
        let inspector = Binding(
            get: { presented },
            set: { newValue in
                // Ignore late writes from a previous task or presentation.
                guard session.workspace === workspace, workspace.selectedTab === task,
                      layout.showsInspector(for: task) == presented else { return }
                layout.setInspector(newValue, for: task)
            }
        )
        let browser = task.browser
        let toolbarContext = CommandContext(layout: task.layout, presentation: commands,
                                            focus: pathEdit == nil ? commandFocus : .text, spaces: spaces)
        let toolbar = ToolbarStore.shared.resolved(scope)
        let tools = WorkspaceTools(layout: toolbar, scope: scope, context: toolbarContext,
                                   isInspectorPresented: inspector)

        let shell = ZStack {
            if layout.width.floatsSidebar {
                detail(session, task: task, tools: tools)
            } else {
                NavigationSplitView(columnVisibility: $columns) {
                    SidebarView(browser: browser, tree: tree, space: session.space)
                        .navigationSplitViewColumnWidth(min: 140, ideal: 168, max: 240)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { sidebarWidth = $0 }
                } detail: {
                    detail(session, task: task, tools: tools)
                }
            }
        }
        .modifier(ShortcutDialogs(request: $request, context: context))
        .focusedSceneValue(\.shortcutContext, context)
        .modifier(FavoritePanel(browser: browser, space: session.space, presentation: favorites))
        .inspector(isPresented: inspector) {
            SelectionInspector(browser: browser, tags: tags, close: { inspector.wrappedValue = false })
                .inspectorColumnWidth(min: 160, ideal: 232, max: 280)
        }
        .background(ToolbarFocus(focus: $commandFocus))
        .sheet(isPresented: $editingToolbar) {
            ToolbarEditor(scope: scope, spaceName: session.space.name, store: .shared)
                .id(scope)
        }
        .sheet(isPresented: $commands.showsCenter) {
            CommandCenter(context: context)
        }
        .sheet(item: $commands.search) { search in
            let workspaceID = session.space.id
            SearchSheet(presentation: search, workspaceID: workspaceID) { id in
                guard search.service.isOnline(search.source) else { return }
                search.browser.openCollection(id: id)
                Task { await collections.refresh(in: search.browser, workspaceID: workspaceID) }
            }
        }
        .modifier(HistoryPresentation(commands: commands, browser: browser, jobs: jobs))
        .sheet(item: $commands.transfer) { TransferSheet(transfer: $0) }
        #if os(macOS)
        .modifier(MenuBarCommands(context: context, favorites: favorites, jobs: jobs, commands: commands))
        .background(ShortcutInput(commands: context, profile: SettingsStore.shared.active))
        .background(FileClipboardHost(workspace: workspace, presentation: commands))
        .background(FloatingToolHost(layout: task.layout, jobs: jobs))
        #endif
        .modifier(LayoutPresetPresentation(layout: task.layout, spaces: spaces,
                                           savingLayout: $savingLayout, removingLayout: $removingLayout))
        .environment(spaces)
        .environment(tags)
        .modifier(CollectionPresentation(navigator: collections, browser: browser, workspaceID: session.space.id))
        .focusedSceneValue(spaces)
        .sheet(item: Binding(get: { spaces?.edit }, set: { spaces?.edit = $0 })) { edit in
            if let spaces {
                SpaceEditor(spaces: spaces, original: edit.original,
                            draft: edit.original ?? SpaceConfiguration(name: ""))
            }
        }
        .alert("工作空间", isPresented: Binding(
            get: { spaces?.failure != nil },
            set: { if !$0 { spaces?.failure = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(spaces?.failure ?? "")
        }

        return shell
            #if DEBUG
            .overlay {
                if WindowTimingProbe.enabled {
                    WindowTimingProbe(mark: .shell).frame(width: 1, height: 1).allowsHitTesting(false)
                }
            }
            #endif
            .onChange(of: session.space.id) { showsSidebarPopover = false }
            .onChange(of: spaces?.edit?.id) { showsSidebarPopover = false }
            .environment(commands.shelf)
            .environment(commands)
            .focusedSceneValue(commands)
            .navigationTitle(browser.directory?.name ?? (browser.isLive ? "Folio" : "示例文件"))
            .modifier(HideBrowserTitle())
            .onChange(of: ObjectIdentifier(browser)) { pathEdit = nil }
            .onChange(of: browser.currentLocation) { pathEdit = nil }
            .focusedSceneValue(\.browserCommandFocus, pathEdit == nil ? nil : .text)
            .focusedSceneValue(task.layout)
            .onReceive(NotificationCenter.default.publisher(for: .folioJobSubmitted)) { notification in
                if let job = notification.object as? FolioJobSnapshot { jobs.submitted(job) }
            }
            .task(id: browser.localFiles.map { ObjectIdentifier($0.context) }) {
                await session.connect(browser.localFiles)
            }
            .onDisappear { jobs.disconnect() }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { points in
                windowWidth = points
                let width = WindowLayout.Width(points)
                layout.resize(to: width)
                if !width.floatsSidebar { showsSidebarPopover = false }
            }
            .toolbar {
                if layout.width.floatsSidebar {
                    ToolbarItem(placement: .navigation) {
                        Button("显示侧边栏", systemImage: "sidebar.left") {
                            showsSidebarPopover.toggle()
                        }
                        .accessibilityIdentifier("floatingSidebar")
                        .popover(isPresented: $showsSidebarPopover) {
                            SidebarView(browser: browser, tree: tree, space: session.space)
                                // Toolbar popovers are hosted outside the detail view's environment.
                                .environment(favorites)
                                .environment(commands)
                                .environment(spaces)
                                .environment(tags)
                                .environment(collections)
                                .frame(width: 200, height: 380)
                                .onChange(of: browser.currentLocation) { showsSidebarPopover = false }
                        }
                    }
                }
                if workspace.tabs.count > 1 {
                    ToolbarItem(placement: .navigation) {
                        TaskTabMenu(workspace: workspace, expanded: $expandsTaskTabs,
                                    compact: layout.width.floatsSidebar)
                    }
                }
                MainToolbar(
                    layout: task.layout, context: toolbarContext, pathEdit: $pathEdit, tags: tags,
                    isInspectorPresented: inspector,
                    savingLayout: $savingLayout, removingLayout: $removingLayout,
                    compact: layout.width != .regular,
                    availableWidth: windowWidth - (layout.width.floatsSidebar ? 136 : max(136, sidebarWidth))
                        - (workspace.tabs.count > 1 ? (layout.width.floatsSidebar ? 44 : 68) : 0),
                    controls: toolbar?.usesNativeMain == true ? nil : toolbar?.entries.map { $0.control(in: toolbarContext) },
                    mode: toolbar?.displayMode(profile: SettingsStore.shared.active) ?? .automatic,
                    edit: { editingToolbar = true }, favorites: favorites
                )
            }
    }

    private func makeContext(_ session: WindowSession, task: TaskTab) -> CommandContext {
        var context = CommandContext(layout: task.layout, presentation: commands, spaces: spaces, tags: tags,
                                     collections: collections)
        context.window = ShortcutWindow(session: session, favorites: favorites) { action in
            guard session.workspace.selectedTab === task else { return }
            switch action {
            #if os(macOS)
            case .newWindow:
                openWindow(id: MainWindowScene.id, value: MainWindowPolicy.shared.windowToOpen())
            case .closeWindow: NSApp.keyWindow?.performClose(nil)
            case .settings: openSettings()
            case .inbox: MacInbox.shared.showList()
            #endif
            case .inspector: layout.setInspector(!layout.showsInspector(for: task), for: task)
            case .sidebar:
                if layout.width.floatsSidebar { showsSidebarPopover.toggle() }
                else { columns = columns == .detailOnly ? .all : .detailOnly }
            case .path:
                if let current = task.browser.currentLocation {
                    pathEdit = PathEdit(browser: task.browser, current: current, spaces: spaces, tags: tags)
                }
            case .favorites: favorites.showsQuick = true
            case .toolbar: editingToolbar = true
            case .saveLayout: savingLayout = true
            case .taskBar: expandsTaskTabs.toggle()
            default: request = ShortcutRequest(action: action, pane: task.activePane)
            }
        }
        return context
    }

    private func detail(_ session: WindowSession, task: TaskTab, tools: WorkspaceTools) -> some View {
        let workspace = session.workspace
        return VStack(spacing: 0) {
            if task.browser.isLive, let store = FavoriteStore.shared {
                FavoriteList(browser: task.browser, store: store, space: session.space, placement: .toolbar)
                    .id(session.space.id)
            }
            if expandsTaskTabs && workspace.tabs.count > 1 {
                TaskTabStrip(workspace: workspace)
            }
            BottomPanelSplit(panel: session.bottomPanel, layout: task.layout) {
                VStack(spacing: 0) {
                    if layout.width == .focusedPane, !task.layout.hasTools,
                       let target = task.layout.direction.targetPath {
                        Button(action: task.layout.swapDirection) {
                            Label("目标  \(target)", systemImage: "arrow.left.arrow.right")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.borderless)
                        .padding(.vertical, FolioVisualStyle.Spacing.small)
                        .help("交换源和目标")
                        .accessibilityIdentifier("focusedPaneTarget")
                        BrowserPaneContent(pane: task.activePane, layout: task.layout)
                            .id(task.activePane.id)
                    } else {
                        PaneLayoutView(layout: task.layout)
                    }
                }
                .modifier(tools)
                .environment(task.layout)
                .environment(session.jobs)
                .environment(commands)
                .environment(commands.shelf)
                .environment(tags)
                .environment(spaces)
                .environment(collections)
                .environment(favorites)
            }
            Divider()
            BrowserStatusBar(context: tools.context, jobs: session.jobs, panel: session.bottomPanel,
                             workspace: workspace.tabs.count > 1 && expandsTaskTabs ? nil : workspace)
        }
        .overlay(alignment: .top) {
            if let pathEdit, pathEdit.browser === task.browser {
                PathSuggestions(edit: pathEdit) {
                    self.pathEdit = nil
                    pathEdit.browser.listFocusRequest = UUID()
                }
            }
        }
    }
}

private struct HideBrowserTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, iOS 18, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}
