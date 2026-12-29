import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var updates: Task<Void, Never>?

    override init() {
        super.init()
        guard let button = item.button else { return }
        let feed = MenuBarFeed(inbox: MacInbox.shared.inbox) { [weak button] count in
            let label = "Folio，\(count) 条未读"
            button?.setAccessibilityLabel(label)
            button?.toolTip = label
            button?.title = count == 0 ? "" : count > 99 ? " 99+" : " \(count)"
        }
        popover.behavior = .transient
        let content = NSHostingController(rootView: MenuBarContent(feed: feed) { [weak self] action in
            self?.popover.close()
            NSApp.activate()
            MainWindowPolicy.shared.route(action)
        })
        popover.contentViewController = content
        popover.contentSize = content.view.fittingSize
        button.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Folio")
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(toggle(_:))
        updates = Task { await feed.run() }
    }

    func stop() {
        updates?.cancel()
        popover.close()
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc private func toggle(_ button: NSStatusBarButton) {
        if popover.isShown {
            popover.close()
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}

private struct MenuBarContent: View {
    let feed: MenuBarFeed
    let open: (MenuBarAction) -> Void
    private let defaults = MenuBarConfiguration.defaults
    @State private var editing = false
    @State private var layout = MenuBarLayout(
        order: MenuBarConfiguration.defaults.stringArray(forKey: "menuOrder") ?? [],
        hidden: MenuBarConfiguration.defaults.stringArray(forKey: "menuHidden") ?? []
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Folio").font(.headline)
                Spacer()
                Button(editing ? "完成" : "编辑菜单栏") { editing.toggle() }
            }
            if feed.readFailed { Text("无法读取任务与消息").foregroundStyle(.secondary) }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if editing {
                        editor
                    } else {
                        ForEach(layout.visible) { section in row(section) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(2)
            }
            Divider()
            HStack {
                Button("打开 Folio") { open(.main) }
                Spacer()
                Button("关闭菜单栏", action: MenuBarConfiguration.hide)
                Spacer()
                Button("退出 Folio") { NSApp.terminate(nil) }
            }
        }
        .buttonStyle(.borderless)
        .padding(16)
        .frame(width: 320, height: 480, alignment: .leading)
    }

    @ViewBuilder private var editor: some View {
        ForEach(layout.order) { item in
            HStack {
                Toggle(item.title, isOn: Binding(get: { !layout.hidden.contains(item) }, set: { show in
                    if show { layout.hidden.remove(item) } else { layout.hidden.insert(item) }
                    saveLayout()
                }))
                Spacer()
                ForEach([-1, 1], id: \.self) { offset in
                    Button(offset == -1 ? "上移" : "下移", systemImage: offset == -1 ? "chevron.up" : "chevron.down") {
                        layout.move(item, by: offset)
                        saveLayout()
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("menu.move.\(item.id).\(offset)")
                    .disabled((offset == -1 ? layout.order.first : layout.order.last) == item)
                }
            }
        }
        Button("恢复默认") { layout = MenuBarLayout(); saveLayout() }
    }

    private func saveLayout() {
        defaults.set(layout.order.map(\.id), forKey: "menuOrder")
        defaults.set(layout.hidden.map(\.id), forKey: "menuHidden")
    }

    @ViewBuilder private func row(_ section: MenuBarSection) -> some View {
        let data = feed.snapshot
        HStack(spacing: 12) {
            Button { open(section.action) } label: {
                HStack {
                    Label(section.title, systemImage: section.icon)
                    Spacer()
                    if let data {
                        if section == .inbox { Text("\(data.unread) 条未读") }
                        if section == .jobs { Text(data.jobs.isEmpty ? "暂无任务" : "\(data.jobs.count) 项") }
                    }
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("menu.\(section.id)")
            if section == .inbox {
                Button("清空") {
                    guard let newest = data?.messages.first else { return }
                    Task { await feed.clearMessages(through: newest) }
                }
                .disabled(!feed.canClear)
                .help("清空全部消息，保留任务和操作历史")
                .accessibilityIdentifier("menu.inbox.clear")
            }
        }
        if let data, section == .jobs {
            ForEach(data.jobs.prefix(3), id: \.jobID) { job in
                VStack(alignment: .leading) {
                    Text("\(job.kind.operationName) · \(job.jobID.prefix(8))")
                    Text(data.detail(job)).foregroundStyle(.secondary).monospacedDigit()
                        .accessibilityIdentifier("menu.rate.\(job.jobID)")
                    if job.hasBytesTotal, job.bytesTotal > 0 {
                        ProgressView(value: Double(job.bytesDone), total: Double(job.bytesTotal))
                    }
                }
                .font(.callout)
                .padding(.leading, 20)
            }
        }
        if let data, section == .inbox {
            if let error = feed.clearError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            ForEach(data.messages, id: \.id) { message in
                Button {
                    open(.message(instance: message.job.instanceID, id: message.id, job: message.job.jobID))
                } label: {
                    HStack {
                        Circle().fill(Color.accentColor).frame(width: 6).opacity(message.isRead ? 0 : 1)
                        Text(message.title).lineLimit(1)
                        Spacer()
                        Text(message.job.jobID.prefix(8)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .font(.callout)
                .buttonStyle(.plain)
                .accessibilityIdentifier("menu.message.\(message.id)")
            }
        }
    }
}
