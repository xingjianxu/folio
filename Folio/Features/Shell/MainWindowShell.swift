import SwiftUI

struct MainWindowShell: View {
    @State private var session: WindowSession?
    @State private var pendingDirectories: [URL] = []
    @State private var spaces: SpaceSwitcher?
    @State private var commandFocus = BrowserCommandFocus.browser
    @State private var pathEdit: PathEdit?
    @State private var editingToolbar = false
    @State private var savingLayout = false
    @State private var removingLayout: LayoutPreset?
    @State private var remoteStorage: RemoteStorageRequest?
    #if os(macOS)
    @Environment(\.tabWindow) private var window
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var tree = DirectoryTree()
    @State private var layout = WindowLayout()
    @State private var windowWidth: CGFloat = 720
    @State private var sidebarWidth: CGFloat = 168
    @State private var toolsWidth: CGFloat = 200
    @State private var tags = TagSession.shared
    @State private var collections = CollectionNavigator()
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var showsSidebarPopover = false
    @State private var commands = CommandPresentation()
    @State private var favorites = FavoritePresentation()
    @State private var request: ShortcutRequest?

    private struct RemoteStorageRequest: Identifiable {
        let draft: NetworkConnection
        let browser: BrowserState
        var id: UUID { draft.id }
    }

    var body: some View {
        Group {
            if let session { content(session) } else { ProgressView() }
        }
        .modifier(FolioThemeModifier())
        .onReceive(NotificationCenter.default.publisher(for: .folioEditSaved)) { notification in
            guard let workspace = session?.workspace, let edit = notification.object as? FolioJobItemResult else { return }
            for case .tool(let pane) in workspace.layout.root.leaves { pane.refreshPreview(after: edit) }
        }
        .onOpenURL { url in
            guard url.isFileURL, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
            if let session {
                session.workspace.activePane.openExternalDirectory(url)
            } else {
                pendingDirectories.append(url)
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
            }
            #endif
            if session == nil { session = WindowSession() }
            for directory in pendingDirectories {
                session?.workspace.activePane.openExternalDirectory(directory)
            }
            pendingDirectories.removeAll()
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
        let context = makeContext(session, workspace: workspace)
        let scope = ToolbarStore.Scope(space: session.space.id, pane: workspace.activePane.id)
        let presented = layout.showsInspector(for: workspace)
        let inspector = Binding(
            get: { presented },
            set: { newValue in
                // Ignore late writes from a previous workspace or presentation.
                guard session.workspace === workspace,
                      layout.showsInspector(for: workspace) == presented else { return }
                layout.setInspector(newValue, for: workspace)
            }
        )
        let browser = workspace.browser
        let toolbarContext = CommandContext(layout: workspace.layout, presentation: commands,
                                            focus: pathEdit == nil ? commandFocus : .text, spaces: spaces)
        let toolbar = ToolbarStore.shared.resolved(scope)
        let tools = WorkspaceTools(layout: toolbar, scope: scope, context: toolbarContext,
                                   isInspectorPresented: inspector)

        let shell = ZStack {
            if layout.width.floatsSidebar {
                detail(session, workspace: workspace, tools: tools)
            } else {
                NavigationSplitView(columnVisibility: $columns) {
                    sidebar(session, browser: browser)
                        .navigationSplitViewColumnWidth(min: 140, ideal: 168, max: 240)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { sidebarWidth = $0 }
                } detail: {
                    detail(session, workspace: workspace, tools: tools)
                }
            }
        }
        .modifier(ShortcutDialogs(request: $request, context: context))
        .focusedSceneValue(\.shortcutContext, context)
        .environment(\.favoriteDestination, context.window?.favoriteDestination)
        .environment(favorites)
        .alert("收藏夹", isPresented: Binding(
            get: { favorites.message != nil }, set: { if !$0 { favorites.message = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favorites.message ?? "")
        }
        .inspector(isPresented: inspector) {
            SelectionInspector(browser: browser, tags: tags, close: { inspector.wrappedValue = false })
                .inspectorColumnWidth(min: 160, ideal: 232, max: 280)
        }
        .background(ToolbarFocus(focus: $commandFocus))
        .sheet(isPresented: $editingToolbar) {
            ToolbarEditor(scope: scope, spaceName: session.space.name, store: .shared)
                .id(scope)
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
        .sheet(item: $remoteStorage) { request in
            ConnectionEditor(mounts: FolioContext.shared.network, draft: request.draft, browser: request.browser,
                             onConnectionIssue: { [weak commands = commands] in commands?.remoteStorageIssue = $0 })
                .background(SheetKeyInput.naming)
        }
        .alert("远程存储连接", isPresented: Binding(
            get: { commands.remoteStorageIssue != nil }, set: { if !$0 { commands.remoteStorageIssue = nil } }
        )) {
            Button("好") {}
        } message: {
            Text(commands.remoteStorageIssue ?? "")
        }
        #if os(macOS)
        .modifier(MenuBarCommands(context: context, jobs: jobs, commands: commands))
        .background(ShortcutInput(commands: context, profile: SettingsStore.shared.active))
        .background(WindowSheetObserver(session: session, commands: commands))
        .background {
            if commands.showsCenter { CommandCenterHost(commands: context) }
        }
        .background(FileClipboardHost(workspace: workspace, presentation: commands))
        .background(FloatingToolHost(layout: workspace.layout, jobs: jobs))
        #endif
        .modifier(LayoutPresetPresentation(layout: workspace.layout, spaces: spaces,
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
        .alert("新建工作空间组", isPresented: Binding(
            get: { spaces?.grouping != nil },
            set: { if !$0 { spaces?.grouping = nil } }
        ), presenting: spaces?.grouping) { original in
            TextField("组名", text: Binding(get: { spaces?.groupName ?? "" }, set: { spaces?.groupName = $0 }))
            Button("取消", role: .cancel) {}
            Button("创建") { spaces?.createGroup(for: original) }
                .disabled(spaces?.availableGroupName == nil || spaces?.session.space != original)
        }
        .alert("工作空间", isPresented: Binding(
            get: { spaces?.failure != nil },
            set: { if !$0 { spaces?.failure = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(spaces?.failure ?? "")
        }

        let bookmarks = browser.isLive ? FavoriteStore.shared : nil
        let hasBookmarks = bookmarks?.entries.contains {
            $0.parentID == nil && session.space.includesFavorite(root: $0)
        } == true
        let minimumBookmarks: CGFloat = hasBookmarks ? 100 : 0
        return shell
            .toolbar {
                if layout.width.floatsSidebar {
                    ToolbarItem(placement: .navigation) {
                        floatingSidebarButton(session, browser: browser)
                    }
                    .withoutTitleBarBackground()
                }
                if hasBookmarks, let store = bookmarks {
                    ToolbarItem(placement: .navigation) {
                        BookmarkHost {
                            FavoriteList(browser: browser, store: store, space: session.space, surface: .toolbar)
                                .id(session.space.id)
                                .environment(favorites)
                                .environment(commands)
                                .environment(spaces)
                                .environment(tags)
                                .environment(collections)
                                .modifier(FolioThemeModifier())
                                .frame(maxWidth: max(minimumBookmarks, toolbarWidth - toolsWidth), alignment: .leading)
                                .fixedSize()
                        }
                    }
                    .withoutTitleBarBackground()
                }
                // Let the window handle dragging and double-clicks in the space between items.
                ToolbarItem(placement: .principal) { Spacer() }
                ToolbarItem(placement: .primaryAction) {
                    MainToolbar(
                        layout: workspace.layout, context: toolbarContext,
                        isInspectorPresented: inspector,
                        savingLayout: $savingLayout, removingLayout: $removingLayout,
                        compact: layout.width.floatsSidebar,
                        controls: toolbar?.usesStandardMain == true ? nil :
                            toolbar?.titleBarEntries.map { $0.control(in: toolbarContext) },
                        mode: toolbar?.displayMode(profile: SettingsStore.shared.active) ?? .automatic,
                        edit: { editingToolbar = true }
                    )
                    .frame(maxWidth: max(180, toolbarWidth - minimumBookmarks))
                    .fixedSize()
                    .id(layout.width.floatsSidebar)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { toolsWidth = $0 }
                }
                .withoutTitleBarBackground()
            }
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
            .onChange(of: ObjectIdentifier(browser)) {
                if pathEdit?.browser !== browser { pathEdit = nil }
            }
            .onChange(of: browser.currentLocation) {
                if pathEdit?.current != browser.currentLocation { pathEdit = nil }
            }
            .focusedSceneValue(\.browserCommandFocus, pathEdit == nil ? nil : .text)
            .focusedSceneValue(workspace.layout)
            .onReceive(NotificationCenter.default.publisher(for: .folioJobSubmitted)) { notification in
                guard let job = notification.object as? FolioJobSnapshot,
                      job.summary.instanceID == jobs.source?.context.instanceID else { return }
                let isNew = job.summary.state == .queued && !jobs.jobs.contains { $0.summary.jobID == job.summary.jobID }
                jobs.submitted(job)
                #if os(macOS)
                if let window, let active = window.policy.activeWindow, active != window.id { return }
                #endif
                if isNew { session.bottomPanel.showsJobs = true }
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
    }

    private var toolbarWidth: CGFloat {
        let leading = layout.width.floatsSidebar || columns == .detailOnly ? 130 : sidebarWidth
        // Leave room for the native item margins and a draggable gap between the two groups.
        return windowWidth - leading - 64
    }

    @ViewBuilder
    private func sidebar(_ session: WindowSession, browser: BrowserState) -> some View {
        let sidebar = SidebarView(browser: browser, tree: tree, space: session.space)
        if #available(macOS 26, *) {
            // The system sidebar toggle keeps its own glass even when shared backgrounds are hidden.
            sidebar
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    ToolbarItem { sidebarButton.accessibilityIdentifier("toggleSidebar") }
                        .sharedBackgroundVisibility(.hidden)
                }
        } else {
            sidebar
        }
    }

    private var sidebarButton: some View {
        let collapsed = layout.width.floatsSidebar || columns == .detailOnly
        let title = collapsed ? "显示侧边栏" : "隐藏侧边栏"
        return Button(title, systemImage: "sidebar.left", action: toggleSidebar)
            .help(SettingsStore.shared.active.hint(title, for: .window(.sidebar)))
    }

    private func floatingSidebarButton(_ session: WindowSession, browser: BrowserState) -> some View {
        sidebarButton
            .accessibilityIdentifier("floatingSidebar")
            .popover(isPresented: $showsSidebarPopover) {
                SidebarView(browser: browser, tree: tree, space: session.space)
                    .environment(favorites)
                    .environment(commands)
                    .environment(spaces)
                    .environment(tags)
                    .environment(collections)
                    .frame(width: 200, height: 380)
                    .onChange(of: browser.currentLocation) { showsSidebarPopover = false }
            }
    }

    private func toggleSidebar() {
        if layout.width.floatsSidebar { showsSidebarPopover.toggle() }
        else { columns = columns == .detailOnly ? .all : .detailOnly }
    }

    private func makeContext(_ session: WindowSession, workspace: WorkspaceState) -> CommandContext {
        var context = CommandContext(layout: workspace.layout, presentation: commands, spaces: spaces, tags: tags,
                                     collections: collections)
        context.window = ShortcutWindow(session: session, favorites: favorites) { action in
            guard session.workspace === workspace else { return }
            switch action {
            #if os(macOS)
            case .newWindow:
                openWindow(id: MainWindowScene.id, value: MainWindowPolicy.shared.windowToOpen())
            case .closeWindow: window?.close()
            case .addRemoteStorage:
                remoteStorage = .init(draft: NetworkConnection(profile: SettingsStore.shared.active.id),
                                      browser: workspace.browser)
            case .networkConnections:
                FolioContext.shared.network.showSettings = true
                openSettings()
            case .settings: openSettings()
            case .inbox: MacInbox.shared.showList()
            #endif
            case .inspector: layout.setInspector(!layout.showsInspector(for: workspace), for: workspace)
            case .sidebar: toggleSidebar()
            case .path:
                if let current = workspace.browser.currentLocation {
                    pathEdit = PathEdit(browser: workspace.browser, current: current, spaces: spaces, tags: tags)
                }
            case .toolbar: editingToolbar = true
            case .saveLayout: savingLayout = true
            default: request = ShortcutRequest(action: action, pane: workspace.activePane)
            }
        }
        return context
    }

    private func detail(_ session: WindowSession, workspace: WorkspaceState, tools: WorkspaceTools) -> some View {
        VStack(spacing: 0) {
            BottomPanelSplit(panel: session.bottomPanel, layout: workspace.layout, jobs: session.jobs) {
                VStack(spacing: 0) {
                    if layout.width == .focusedPane, !workspace.layout.hasTools,
                       let target = workspace.layout.direction.targetPath {
                        Button(action: workspace.layout.swapDirection) {
                            Label("目标  \(target)", systemImage: "arrow.left.arrow.right")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.borderless)
                        .padding(.vertical, FolioVisualStyle.Spacing.small)
                        .help("交换源和目标")
                        .accessibilityIdentifier("focusedPaneTarget")
                        BrowserPaneContent(pane: workspace.activePane, layout: workspace.layout)
                            .id(workspace.activePane.id)
                    } else {
                        PaneLayoutView(layout: workspace.layout)
                    }
                }
                .environment(\.paneNavigation, PaneNavigation(space: session.space.id, context: tools.context, edit: $pathEdit))
                .modifier(tools)
                .environment(workspace.layout)
                .environment(session.jobs)
                .environment(commands)
                .environment(commands.shelf)
                .environment(tags)
                .environment(spaces)
                .environment(collections)
                .environment(favorites)
            }
            Divider()
            BrowserStatusBar(context: tools.context, jobs: session.jobs, panel: session.bottomPanel)
        }
    }
}

private extension ToolbarContent {
    @ToolbarContentBuilder
    func withoutTitleBarBackground() -> some ToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
