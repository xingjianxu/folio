import SwiftUI

struct ToolPaneView: View {
    let tool: ToolPane
    let layout: PaneLayout
    @Environment(JobMonitor.self) private var jobs

    var body: some View {
        let displayed = tool.displayed(in: layout, jobs: jobs.jobs)
        VStack(spacing: 0) {
            HStack(spacing: FolioVisualStyle.Spacing.medium) {
                title(for: displayed ?? tool.content)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if case let .group(id) = tool.follow, let group = layout.groupSource(id)?.link.group {
                    LinkGroupBadge(group: group, paused: false)
                }
                if tool.content != .shelf { followMenu }
                if case .jobs = displayed {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await jobs.refresh() } }
                        .disabled(jobs.source == nil)
                        .help("重新查询任务")
                }
                #if os(macOS)
                Button(tool.isFloating ? "停靠面板" : "浮动面板",
                       systemImage: tool.isFloating ? "arrow.down.left.square" : "arrow.up.right.square") {
                    layout.setFloating(!tool.isFloating, for: tool)
                }
                .help(tool.isFloating ? "停靠回原布局" : "在浮动窗口中显示")
                .accessibilityIdentifier(tool.isFloating ? "dockToolPane" : "floatToolPane")
                #endif
                let terminal = tool.content == .terminal
                Button(terminal ? "收起终端" : "关闭面板", systemImage: terminal ? "chevron.down" : "xmark") {
                    layout.closeTool(tool)
                }
                .help(terminal ? "收起终端，保留会话" : "关闭面板")
                .accessibilityIdentifier("closeToolPane")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .padding(.horizontal, FolioVisualStyle.Spacing.medium)
            .frame(height: 30)
            .background(.bar)
            Divider()
            content(for: displayed)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        #if os(macOS)
        .modifier(ImageEditorPresentation(browser: tool.source(in: layout)?.browser ?? layout.activePane.browser))
        .modifier(TextEditorPresentation(browser: tool.source(in: layout)?.browser ?? layout.activePane.browser))
        .overlay {
            if !tool.isFloating { TabDockDrop(layout: layout, leaf: tool.id) }
        }
        #endif
    }

    private var followMenu: some View {
        let mode = tool.follow
        let source = tool.source(in: layout)
        let position = source.map(layout.position(of:))
        let label: (title: String, icon: String)
        switch mode {
        case .automatic: label = ("自动跟随", "link")
        case .bound: label = (position.map { "固定到\($0)" } ?? "来源已关闭", "pin.fill")
        case .group: label = (source?.link.group?.name ?? "来源已关闭", "link.circle.fill")
        case .independent: label = ("独立", "pause.circle")
        }
        return Menu {
            Picker("联动方式", selection: Binding(
                get: { tool.follow },
                set: { tool.setFollow($0, in: layout, jobs: jobs.jobs) }
            )) {
                Text("自动跟随").tag(ToolPane.Follow.automatic)
                ForEach(layout.panes) { pane in
                    let location = pane.browser.tabTitle ?? "位置不可用"
                    Text("固定到\(layout.position(of: pane)) · \(location)").tag(ToolPane.Follow.bound(pane.id))
                }
                ForEach(layout.linkGroups) { group in
                    Text("联动组「\(group.name)」 · \(group.tint.rawValue)").tag(ToolPane.Follow.group(group.id))
                }
                if source == nil, mode != .independent {
                    Text("来源已关闭").tag(mode).disabled(true)
                }
                Text("独立，保留当前内容").tag(ToolPane.Follow.independent)
                    .disabled(source == nil && mode != .independent)
            }
            .pickerStyle(.inline)
        } label: {
            Label(label.title, systemImage: label.icon)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("联动方式：\(label.title)")
        .accessibilityLabel("联动方式")
        .accessibilityValue(label.title)
        .accessibilityIdentifier("toolFollowMenu")
    }

    @ViewBuilder private func title(for content: ToolPane.Content) -> some View {
        switch content {
        case .shelf: Text("暂存区").accessibilityIdentifier("paneShelfTitle")
        case .terminal: TerminalSessionMenu(tool: tool, layout: layout)
        case .inspector: Text("检查器").accessibilityIdentifier("paneInspectorTitle")
        case .jobs: Text("后台任务").accessibilityIdentifier("paneJobsTitle")
        case .preview(let preview):
            Text(preview?.title ?? "预览")
                .help(preview?.title ?? "预览")
                .accessibilityIdentifier("panePreviewTitle")
        }
    }

    @ViewBuilder private func content(for displayed: ToolPane.Content?) -> some View {
        switch displayed {
        case .shelf:
            ShelfPanel(browser: layout.activePane.browser)
        case .terminal:
            TerminalPanel(tool: tool, layout: layout)
        case nil:
            Text("来源已关闭，请重新选择联动面板")
                .foregroundStyle(.secondary)
                .padding()
                .accessibilityIdentifier("toolSourceMissing")
        case .inspector(let details):
            SelectionInspector(details: details)
        case .jobs(let references):
            JobPanel(monitor: jobs, showsHeader: false, references: references)
                .task { if jobs.errorMessage == nil { await jobs.refresh() } }
        case .preview(nil):
            Text("选择可预览的项目").foregroundStyle(.secondary)
                .accessibilityIdentifier("panePreviewEmpty")
        case .preview(let preview?):
            switch preview {
            case .sample:
                if let item = preview.sampleItem { FilePreviewContent(item: item, localFiles: nil) }
                else { Text("预览不可用") }
            case .local(let reference):
                let browser = tool.source(in: layout)?.browser ?? layout.activePane.browser
                FilePreviewContent(reference: reference, browser: browser)
            }
        }
    }
}

private extension PanePreview {
    var sampleItem: BrowserItem? {
        guard case let .sample(location, id) = self else { return nil }
        return try? SampleDirectorySource().directory(at: location).items.first { $0.id == id }
    }

    var title: String {
        switch self {
        case .sample: sampleItem?.name ?? "预览"
        case .local(let saved):
            URL(filePath: String(decoding: saved.location.address.local.path, as: UTF8.self)).lastPathComponent
        }
    }
}
