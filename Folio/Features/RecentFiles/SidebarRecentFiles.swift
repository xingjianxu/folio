import SwiftUI

struct SidebarRecentFiles: View {
    let browser: BrowserState
    let context: FolioContext?
    let visibility: VisibilitySettings
    @Environment(\.folioRowMetrics) private var metrics
    @State private var collapsed = false

    private struct Request: Equatable {
        let id: ObjectIdentifier?
        let retry: Int
    }

    var body: some View {
        let listing = context.map {
            $0.recentFiles.sidebar(source: $0.source, visibility: visibility,
                                   excludeHidden: !browser.sidebarShowsHidden(using: visibility))
        }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SidebarDisclosure(title: "最近使用", isCollapsed: collapsed) { collapsed.toggle() }
                    .accessibilityIdentifier("sidebar.section.recentFiles")
                if !collapsed, let listing, listing.items != nil, let failure = listing.failure {
                    retryButton(listing, failure).labelStyle(.iconOnly)
                }
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.small)
            .padding(.bottom, 3)
            if !collapsed {
                VStack(spacing: 0) {
                    if let items = listing?.items {
                        if items.isEmpty {
                            Text("暂无最近使用的文件").font(.callout).foregroundStyle(.secondary)
                                .frame(height: metrics.rowHeight)
                        }
                        ForEach(items) { item in shortcut(item) }
                    } else if let listing, let failure = listing.failure {
                        retryButton(listing, failure).frame(height: metrics.rowHeight)
                    } else {
                        Text("正在读取…").font(.callout).foregroundStyle(.secondary)
                            .frame(height: metrics.rowHeight * CGFloat(RecentFiles.Sidebar.limit), alignment: .top)
                    }
                    if let context {
                        SidebarDirectoryButton(browser: browser, target: .recentFiles(source: context.source)) {
                            ViewAllLabel()
                        }
                        .accessibilityIdentifier("sidebar.recentFiles.all")
                    } else {
                        ViewAllLabel().foregroundStyle(.secondary)
                    }
                }
                .transaction { $0.disablesAnimations = true }
                .task(id: Request(id: listing?.id, retry: listing?.retry ?? 0)) {
                    if let context, let listing { await listing.observe(context.recentFiles) }
                }
            }
        }
    }

    struct ViewAllLabel: View {
        @Environment(\.folioRowMetrics) private var metrics

        var body: some View {
            FolioDensityLabel(title: Text("查看全部")) {
                FolioRowIcon(image: Image(systemName: "clock"), isFile: false)
                    .frame(width: metrics.fileIconSize)
            }
        }
    }

    private func retryButton(_ listing: RecentFiles.Sidebar, _ failure: String) -> some View {
        Button("读取失败，重试", systemImage: "arrow.clockwise") { listing.retry += 1 }
            .buttonStyle(.borderless)
            .help(failure)
    }

    @ViewBuilder
    private func shortcut(_ item: BrowserItem) -> some View {
        if let resource = item.resource, let file = item.recentFile {
            FolioDensityLabel(title: Text(verbatim: item.name), icon: {
                RecentFileIcon(item: item)
            })
                .contentShape(Rectangle())
                #if DEBUG
                .overlay {
                    if WindowTimingProbe.enabled {
                        WindowTimingProbe(mark: .recent).frame(width: 1, height: 1).allowsHitTesting(false)
                    }
                }
                #endif
                .help(file.url.path)
                .onTapGesture(count: 2) { browser.showRecentFile(resource, open: .system) }
                .onTapGesture { browser.showRecentFile(resource) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("sidebar.recentFile." + item.name)
                .accessibilityAction { browser.showRecentFile(resource) }
                .contextMenu {
                    Button("打开") { browser.showRecentFile(resource, open: .system) }
                    Button("打开方式…") { browser.showRecentFile(resource, open: .chooseApplication) }
                    Divider()
                    Button("复制路径") {
                        Task {
                            guard await RecentFiles.canCopyPath(file.url, for: resource),
                                  browser.localFiles?.context === context else { return }
                            PathClipboard.copy(file.url.path)
                        }
                    }
                }
        }
    }
}

private struct RecentFileIcon: View {
    let item: BrowserItem
    @State private var icon: Image?

    var body: some View {
        let cached = SystemFileIcons.shared.cachedIcon(for: item).map(Image.init(nsImage:))
        FolioRowIcon(image: cached ?? icon ?? Image(systemName: "doc"), isFile: true)
            .task(id: item.name) {
                guard cached == nil else { return }
                await Task.yield()
                if !Task.isCancelled { icon = Image(item: item) }
            }
    }
}
