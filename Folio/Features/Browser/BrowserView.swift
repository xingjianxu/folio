import SwiftUI

private extension BrowserState {
    var creationSheet: BrowserNameEdit? {
        get { nameEdit?.command == .rename ? nil : nameEdit }
        set { if nameEdit?.command != .rename { nameEdit = newValue } }
    }

    var archiveSheet: ArchivePlan? {
        get {
            if case .rename = archivePlan?.operation { return nil }
            return archivePlan
        }
        set { if archiveSheet != nil { archivePlan = newValue } }
    }
}

struct BrowserView: View {
    let browser: BrowserState
    @Environment(\.folioTheme) private var theme
    @Environment(SpaceSwitcher.self) private var spaces: SpaceSwitcher?
    @Environment(PaneState.self) private var pane: PaneState?
    @Environment(TagSession.self) private var tags: TagSession?
    @Environment(JobMonitor.self) private var jobs: JobMonitor?
    @State private var copyVisit = CopyPlaceholderVisit()
    @State private var copyRows: [CopyTarget] = []

    private struct CopyInput: Equatable {
        let location: FolioLocation?
        let enteredAt: Date
        let jobs: [FolioJobSnapshot]
    }

    private var copyInput: CopyInput {
        CopyInput(location: browser.currentLocation?.fileLocation, enteredAt: browser.directoryEnteredAt,
                  jobs: jobs?.jobs.filter { $0.summary.kind == .copy } ?? [])
    }

    var body: some View {
        @Bindable var browser = browser
        content
            .onChange(of: copyInput, initial: true) { _, input in
                copyRows = copyVisit.rows(in: input.location, enteredAt: input.enteredAt, jobs: input.jobs)
            }
            .environment(\.folioRowMetrics, theme.listRows.zoom(by: browser.rowZoom))
            .onChange(of: theme.listRows.rowHeight) { browser.rowZoom = 0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                if browser.listing.hasDirectory, browser.flatOptions == nil,
                   browser.requestID != nil || browser.pendingSelection != nil {
                    ProgressView().controlSize(.small).padding(4)
                }
            }
            .modifier(RenamePresentation(browser: browser.archive?.list ?? browser))
            .overlay(alignment: .bottom) {
                if let notice = browser.archiveNotice {
                    Text(notice)
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding()
                        .allowsHitTesting(false)
                        .task(id: notice) {
                            try? await Task.sleep(for: .seconds(4))
                            if !Task.isCancelled, browser.archiveNotice == notice { browser.archiveNotice = nil }
                        }
                }
            }
            .sheet(item: $browser.archiveSheet) { plan in
                ArchiveSheet(plan: plan)
            }
            .alert("压缩包", isPresented: Binding(get: { browser.archiveError != nil }, set: {
                if !$0 { browser.archiveError = nil }
            })) { Button("好") { browser.archiveError = nil } } message: {
                Text(browser.archiveError ?? "")
            }
            .onChange(of: browser.adaptationRequest(.shared), initial: true) {
                browser.adaptView(settings: .shared, templates: .shared)
            }
            .onChange(of: browser.viewSource, initial: true) {
                if browser.namedViewID == nil, browser.listLayout == nil, let source = browser.viewSource {
                    let saved = SavedViewStore.shared.standardView(for: source)
                    browser.listLayout = saved?.listLayout
                    browser.listNameWidth = saved?.listNameWidth
                }
            }
            .sheet(item: $browser.openFailures) { failures in
                VStack(alignment: .leading, spacing: 12) {
                    Label("\(failures.items.count) 项未能打开", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(failures.items) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.name).fontWeight(.medium)
                                    Text(item.reason).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                    .scrollBounceBehavior(.basedOnSize)
                    Button("关闭") { browser.openFailures = nil }
                        .keyboardShortcut(.defaultAction)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(width: 380)
                .padding(20)
            }
            .sheet(item: $browser.creationSheet) { edit in
                BrowserNameSheet(browser: browser, edit: edit)
            }
            .sheet(item: $browser.deletion) { confirmation in
                DeleteSheet(browser: browser, confirmation: confirmation)
            }
            .task(id: browser.pendingOutput) {
                await browser.refreshMissingOutput()
            }
            .onChange(of: ObjectIdentifier(browser), initial: true) {
                tags?.attach(browser)
            }
            .modifier(BrowserPrefetchTask(browser: browser))
            .task(id: browser.subscriptionID) {
                await browser.observeDirectory()
            }
            .task(id: browser.requestID) {
                let space = pane?.selectedTab.permanentBrowser === browser ? spaces?.session.space.id : nil
                await browser.loadPending(historySpace: space)
            }
    }

    @ViewBuilder private var content: some View {
        if let archive = browser.archive {
            ArchiveBrowser(browser: browser, session: archive).id(ObjectIdentifier(archive))
        } else if !browser.listing.hasDirectory {
            if browser.requestID != nil {
                ProgressView("正在读取目录…")
            } else {
                ContentUnavailableView {
                    Label(browser.canReturnToStart ? "位置不可用" : "无法读取目录", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(browser.errorMessage ?? "未能加载文件列表。")
                } actions: {
                    if browser.canReturnToStart {
                        Button("返回起始目录", action: browser.returnToStart)
                            .accessibilityIdentifier("returnToStart")
                    }
                    retryButton
                }
            }
        } else {
            VStack(spacing: 0) {
                if let views = BrowserViews(browser: browser), views.showsBar {
                    BrowserViewBar(views: views)
                    Divider()
                }
                if let collection = browser.listing.collection {
                    CollectionBrowserBar(browser: browser, snapshot: collection)
                        .id(collection.collection.id)
                    Divider()
                }
                if let options = browser.flatOptions {
                    FlatBrowserBar(browser: browser, options: options)
                    Divider()
                }
                if browser.failedLocation != nil || browser.listing.warning != nil {
                    HStack {
                        Label(browser.errorMessage ?? browser.listing.warning ?? "无法读取目录",
                              systemImage: "exclamationmark.triangle")
                        Spacer()
                        retryButton
                    }
                    .padding(8)
                }

                if let notice = browser.boardNotice {
                    HStack {
                        Text(notice)
                        Spacer()
                        Button("关闭") { browser.boardNotice = nil }
                    }
                    .padding(8)
                }
                // Short-circuit paged lists before reading visibleItems so block
                // arrivals do not subscribe the whole BrowserView to listing.snapshot.
                let isPagedList = browser.presentedKind == .list
                    && browser.listing.version != nil
                    && (browser.listing.total ?? 0) > 0
                    && tags?.activeFilter == nil
                    && !BrowserAttributeView.isNeeded(in: browser)
                if isPagedList {
                    let placeholders = copyRows.isEmpty ? [] : visibleCopyRows(among: browser.visibleItems)
                    BrowserFileList(browser: browser, items: [], copyRows: placeholders)
                        .id(pane.map(ObjectIdentifier.init) ?? ObjectIdentifier(browser))
                } else {
                    let items = browser.tagEnrichedVisibleItems(using: tags)
                    let placeholders = copyRows.isEmpty ? [] : visibleCopyRows(among: items)
                    if let tags, tags.activeFilter != nil {
                        TagNavigationBar(tags: tags, matchCount: items.count)
                        Divider()
                    }
                    if browser.presentedKind == .graph {
                        BrowserResultPage(browser: browser, items: items, loadingTitle: "正在读取关联…") { rows in
                            BrowserGraphView(browser: browser, items: rows)
                        }
                        .id(browser.currentLocation)
                    } else if browser.presentedKind == .map {
                        BrowserResultPage(browser: browser, items: items, loadingTitle: "正在读取位置…") { rows in
                            BrowserMapView(browser: browser, items: rows)
                        }
                        .id(browser.currentLocation)
                    } else if browser.presentedKind == .canvas {
                        BrowserResultPage(browser: browser, items: items, loadingTitle: "正在读取画布…") { rows in
                            BrowserCanvasView(browser: browser, items: rows)
                        }
                        .id(browser.currentLocation)
                    } else if items.isEmpty && placeholders.isEmpty && browser.filterQuery.isEmpty && browser.listing.warning == nil {
                        if browser.presentedKind == .list && browser.requestID == nil && browser.errorMessage == nil {
                            BrowserFileList(browser: browser, items: [])
                                .overlay {
                                    emptyState
                                        .padding(.top, 28)
                                        .allowsHitTesting(browser.hiddenCount > 0 || tags?.activeFilter != nil)
                                }
                        } else {
                            emptyState
                                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                                .background { BrowserPointerInput(browser: browser) }
                                .overlay { FileContextMenu(browser: browser) }
                        }
                    } else if browser.presentedKind == .treemap {
                        BrowserResultPage(browser: browser, items: items, loadingTitle: "正在读取空间占用…") { rows in
                            BrowserTreemapView(browser: browser, items: rows)
                        }
                        .id(browser.currentLocation)
                    } else if browser.presentedKind == .board, let collectionID = browser.collectionID, !items.isEmpty {
                        if let context = browser.localFiles?.context {
                            let board = BrowserBoardView(browser: browser, items: items, collectionID: collectionID, context: context)
                            board.id(board.selection)
                        } else {
                            ContentUnavailableView("当前目录没有项目状态信息", systemImage: "network.slash")
                        }
                    } else {
                        // A paged list looks up each row in its live block. Supplying
                        // the flattened resident pages here would rebuild it on every arrival.
                        let pagedList = browser.presentedKind == .list && browser.listing.version != nil
                        let list = BrowserFileList(browser: browser, items: pagedList ? [] : items, copyRows: placeholders)
                        if BrowserAttributeView.isNeeded(in: browser), !items.isEmpty {
                            BrowserAttributeView(browser: browser, items: items)
                                .id(browser.currentLocation)
                        } else if browser.viewKind == .columns, browser.viewSource != nil {
                            BrowserColumns(browser: browser, items: items, active: list)
                                .id(ObjectIdentifier(browser))
                        } else {
                            // A spring-loaded preview replaces the displayed browser
                            // while the pane's native drag source is still in use.
                            // Keep the layout change observer alive when switching between
                            // a native list and a grid. The grid owns its tab-specific state.
                            list.id(pane.map(ObjectIdentifier.init) ?? ObjectIdentifier(browser))
                        }
                    }
                }
            }
        }
    }

    private func visibleCopyRows(among items: [BrowserItem]) -> [CopyTarget] {
        guard !copyRows.isEmpty, browser.presentedKind == .list, browser.viewKind != .columns,
              browser.flatOptions == nil, tags?.activeFilter == nil,
              let location = browser.currentLocation?.fileLocation,
              case let .local(directory)? = location.address.value else { return [] }
        let query = DirectoryQuery(location: browser.currentLocation, ascending: browser.isAscending,
                                   text: browser.filterQuery, locate: browser.isQuickFind,
                                   excludeHidden: !browser.showsHiddenItems, options: browser.filterOptions,
                                   visibility: browser.visibility)
        guard let filter = try? DirectoryFilter(query.request(at: location, offset: 0, limit: 1), at: nil)
        else { return [] }
        let existing = Set(items.compactMap { $0.resource?.address.local.path })
        return copyRows.filter { row in
            guard LocalFiles.path(of: row.url.deletingLastPathComponent()) == directory.path,
                  browser.showsHiddenItems || !row.name.hasPrefix(".") else { return false }
            let path = LocalFiles.path(of: row.url)
            guard !existing.contains(path) else { return false }
            let entry = FolioResource.with {
                $0.displayName = row.name
                $0.address.local.path = path
                $0.address.local.kind = row.isDirectory ? .directory : .file
            }
            return (browser.showsHiddenItems || !filter.hidden(entry)) && filter.match(entry) != nil
        }
    }

    private var emptyState: some View {
        Group {
            if let tags, tags.activeFilter != nil {
                ContentUnavailableView {
                    Label("当前目录没有匹配此标签的项目", systemImage: "tag")
                } actions: {
                    Button("清除标签筛选", action: tags.clearFilter)
                        .accessibilityIdentifier("clearEmptyTagFilter")
                }
            } else if browser.flatOptions != nil {
                if browser.requestID != nil {
                    ProgressView("正在平铺浏览…")
                } else if browser.errorMessage == nil {
                    emptyFolder("没有符合平铺条件的项目")
                } else {
                    Spacer()
                }
            } else if browser.showsRecentFiles {
                ContentUnavailableView("暂无最近使用的文件", systemImage: "clock",
                                       description: Text("这里显示 Spotlight 已索引的最近打开文件。"))
            } else if browser.hiddenCount > 0 {
                ContentUnavailableView {
                    Label("所有项目均已隐藏", systemImage: "eye.slash")
                } actions: {
                    Button("显示隐藏项目", action: browser.toggleHiddenItems)
                }
            } else {
                if browser.collectionID != nil {
                    ContentUnavailableView("此集合为空", systemImage: "square.stack")
                } else {
                    emptyFolder("此文件夹为空")
                }
            }
        }
    }

    private func emptyFolder(_ title: String) -> some View {
        ContentUnavailableView {
            Label { Text(title) } icon: {
                Image(directoryAt: browser.currentLocation).fileIconSize(64)
            }
        }
    }

    private var retryButton: some View {
        Button("重试", action: browser.retryLoad)
            .accessibilityIdentifier("retryDirectoryLoad")
    }
}

/// Keep plan changes local to the cancellable task. The browser observes the resulting pages.
struct BrowserPrefetchTask: ViewModifier {
    let browser: BrowserState

    func body(content: Content) -> some View {
        content
            .task(id: browser.prefetchID) { await browser.prefetch() }
            // The view can leave between a plan change and its next task.
            .onChange(of: browser.prefetchQueue) { previous, _ in previous.cancel() }
            .onDisappear { browser.prefetchQueue.cancel() }
    }
}

#Preview {
    BrowserView(browser: BrowserState())
}
