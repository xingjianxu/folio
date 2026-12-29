import SwiftUI

struct MessageCenterView: View {
    @Bindable var inbox: JobInbox
    @State private var clearing: MessageEdit?

    var body: some View {
        VStack(spacing: 0) {
            if let error = inbox.error {
                Label(error, systemImage: "bolt.slash").padding()
            }
            if let link = inbox.selection {
                MessageDestination(inbox: inbox, link: link).id(link)
            } else {
                list
            }
        }
        .frame(minWidth: 440, minHeight: 390)
        .alert("无法更改消息", isPresented: Binding(get: { inbox.editError != nil }, set: { if !$0 { inbox.editError = nil } })) {
            Button("好") {}
        } message: { Text(inbox.editError ?? "") }
        .alert("清除此分类的消息？", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
               presenting: clearing) { request in
            Button("取消", role: .cancel) {}
            Button("清除消息", role: .destructive) { Task { await inbox.apply(request) } }
        } message: { _ in
            Text("包括较早页面。任务和操作历史将保留。")
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("分类", selection: Binding(get: { inbox.category }, set: { value in
                    Task { await inbox.filter(value, unreadOnly: inbox.unreadOnly) }
                })) {
                    Text("全部").tag(JobInbox.Category.all)
                    Text("冲突").tag(JobInbox.Category.conflict)
                    Text("异常").tag(JobInbox.Category.exception)
                    Text("恢复").tag(JobInbox.Category.recovery)
                    Text("完成").tag(JobInbox.Category.completion)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityIdentifier("messageCategories")
                Toggle("仅未读", isOn: Binding(get: { inbox.unreadOnly }, set: { value in
                    Task { await inbox.filter(inbox.category, unreadOnly: value) }
                }))
                .fixedSize()
                .accessibilityIdentifier("onlyUnread")
            }
            .padding()
            Divider()
            if inbox.page.messages.isEmpty {
                Spacer()
                if inbox.isReady { ContentUnavailableView("暂无消息", systemImage: "bell") }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(inbox.page.messages, id: \.id) { message in
                            row(message)
                            Divider()
                        }
                    }
                }
                .id(inbox.cursors)
            }
            Divider()
            HStack {
                Text("未读 \(inbox.page.unreadCount)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if !inbox.cursors.isEmpty {
                    Button("较新") { Task { await inbox.navigate(older: false) } }
                }
                if inbox.page.hasMore {
                    Button("较早") { Task { await inbox.navigate(older: true) } }
                }
                if let request = inbox.request(.markRead) {
                    Button("全部标为已读") { Task { await inbox.apply(request) } }
                    Button("清除…") { clearing = inbox.request(.clear) }
                }
                Button("刷新", systemImage: "arrow.clockwise") { Task { await inbox.refresh() } }
                    .labelStyle(.iconOnly)
            }
            .padding()
        }
        .disabled(inbox.writing)
    }

    private func row(_ message: FolioJobMessage) -> some View {
        HStack(spacing: 12) {
            Button {
                inbox.selection = MessageLink(message)
            } label: {
                HStack {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7).opacity(message.isRead ? 0 : 1)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(message.title).fontWeight(message.isRead ? .regular : .semibold)
                        if !message.reason.isEmpty {
                            Text(message.reason).lineLimit(2).help(message.reason)
                        }
                        HStack {
                            Text(Date(timeIntervalSince1970: Double(message.createdMs) / 1000), format: .dateTime.month().day().hour().minute().second())
                            Text("·  任务 \(message.job.jobID.prefix(8))")
                        }
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("message.\(message.id)")
            .help("查看当前任务")
            let title = message.isRead ? "标为未读" : "标为已读"
            Button(title, systemImage: message.isRead ? "envelope" : "envelope.open") {
                update(message, message.isRead ? .markUnread : .markRead)
            }
            .help(title)
            .accessibilityIdentifier("read.\(message.id)")
            Button("清除消息", systemImage: "trash") { update(message, .clear) }
                .help("仅清除此消息，保留任务和操作历史")
                .accessibilityIdentifier("clear.\(message.id)")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .padding(.horizontal)
        .padding(.vertical, 12)
        .disabled(!inbox.isReady)
    }

    private func update(_ message: FolioJobMessage, _ action: JobInbox.Operation) {
        if let request = inbox.request(action, for: message) {
            Task { await inbox.apply(request) }
        }
    }
}

private struct MessageDestination: View {
    let inbox: JobInbox
    let link: MessageLink
    @State private var monitor = JobMonitor()
    @State private var failure: String?
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("消息列表", systemImage: "chevron.left") { inbox.selection = nil }
                Spacer()
                Text("任务 \(link.job.jobID.prefix(8))").foregroundStyle(.secondary)
            }.padding()
            Divider()
            if let failure {
                Spacer()
                Label(failure, systemImage: "exclamationmark.triangle").padding()
                Button("重新查询") { Task { await load() } }
                Spacer()
            } else if loaded {
                JobPanel(monitor: monitor, showsHeader: false, references: [link.job])
            } else {
                Spacer()
                if inbox.isReady { ProgressView() }
                Spacer()
            }
        }
        .task(id: inbox.isReady) { await load() }
        .onDisappear { monitor.disconnect() }
    }

    private func load() async {
        monitor.disconnect()
        failure = nil
        loaded = false
        guard inbox.isReady else { return }
        do {
            let current = try await inbox.source.actions.job(link.job.reference)
            guard !Task.isCancelled, inbox.selection == link else { return }
            monitor.focus(current, on: inbox.source)
            loaded = true
            await inbox.markOpened(link)
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}
