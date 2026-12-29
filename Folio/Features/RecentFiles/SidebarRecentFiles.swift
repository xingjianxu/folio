import SwiftUI

struct SidebarRecentFiles: View {
    let browser: BrowserState
    let context: FolioContext
    @State private var collapsed = false
    @State private var items: [BrowserItem]?
    @State private var failure: String?
    @State private var retry = 0

    private struct Request: Equatable {
        let source: FolioSourceKey
        let visibility: VisibilitySettings
        let excludeHidden: Bool
        let retry: Int
    }

    var body: some View {
        let request = Request(source: context.source, visibility: browser.visibility,
                              excludeHidden: !browser.showsHiddenItems, retry: retry)
        let location = BrowserLocation.recentFiles(source: request.source)
        VStack(spacing: 0) {
            SidebarDisclosure(title: "最近使用", isCollapsed: collapsed) { collapsed.toggle() }
                .accessibilityIdentifier("sidebar.section.recentFiles")
                .padding(.horizontal, FolioVisualStyle.Spacing.small)
                .padding(.bottom, 3)
            if !collapsed {
                VStack(spacing: 0) {
                    if let failure {
                        Button("读取失败，重试", systemImage: "arrow.clockwise") { retry += 1 }
                            .buttonStyle(.borderless)
                            .help(failure)
                    } else if let items {
                        if items.isEmpty {
                            Text("暂无最近使用的文件").font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(items) { item in
                            shortcut(item)
                        }
                    } else {
                        ProgressView("正在读取…").controlSize(.small)
                    }
                    SidebarDirectoryButton(browser: browser, target: location) {
                        FolioDensityLabel(title: "查看全部", systemImage: "clock")
                    }
                    .accessibilityIdentifier("sidebar.recentFiles.all")
                }
                .task(id: request) {
                    failure = nil
                    items = nil
                    let query = DirectoryQuery(location: location, ascending: false, text: "", locate: false,
                                               excludeHidden: request.excludeHidden, visibility: request.visibility)
                    do {
                        for try await snapshot in context.recentFiles.updates() {
                            let loaded = try await snapshot.directory(query, limit: 5)
                            try Task.checkCancellation()
                            items = loaded.items
                        }
                    } catch {
                        if !Task.isCancelled { failure = error.localizedDescription }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func shortcut(_ item: BrowserItem) -> some View {
        if let resource = item.resource, let file = item.recentFile {
            FolioDensityLabel(title: Text(verbatim: item.name), fileIcon: Image(item: item))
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
                    Button("复制路径") { PathClipboard.copy(file.url.path) }
                }
        }
    }
}
