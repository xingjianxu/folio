import SwiftUI

struct HistoryPresentation: ViewModifier {
    @Bindable var commands: CommandPresentation
    let browser: BrowserState
    let jobs: JobMonitor
    @Environment(\.scenePhase) private var phase

    private struct Revision: Equatable {
        let dataSource: ObjectIdentifier?
        let cursor: FolioEventCursor?
        let finished: String?
        let active: Bool
    }

    func body(content: Content) -> some View {
        let key = Revision(
            dataSource: browser.localFiles.map(ObjectIdentifier.init),
            cursor: browser.directory?.cursor,
            finished: jobs.jobs.first(where: { !$0.isTracking })?.summary.jobID,
            active: phase == .active && commands.history == nil
        )
        content
            .sheet(item: $commands.history) { HistorySheet(history: $0) }
            .task(id: key) {
                await commands.refreshUndo(on: key.active ? browser.localFiles : nil)
            }
    }
}

private struct HistorySheet: View {
    private struct Match: Identifiable {
        let record: FolioHistoryRecord
        let items: [FolioJobItemResult]
        var id: String { record.job.summary.jobID }
    }

    let history: OperationHistory
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedOnly = false
    @State private var showingPolicy = false

    var body: some View {
        let file = selectedOnly ? history.selected?.id : nil
        let records = history.records.compactMap { record in
            record.matchingItems(query, file: file).map { Match(record: record, items: $0) }
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("操作历史").font(.headline)
                Spacer()
                if let directory = history.directory, directory.address.local.kind == .directory {
                    Button("安全历史…", systemImage: "shield") { showingPolicy = true }
                        .accessibilityIdentifier("history.policy")
                        .popover(isPresented: $showingPolicy) {
                            DirectoryPolicy(actions: history.localFiles.actions, directory: directory)
                        }
                }
                TextField("文件名、位置、时间或类型", text: $query)
                    .frame(width: 200)
                    .accessibilityIdentifier("history.filter")
                Button("刷新", systemImage: "arrow.clockwise") {
                    Task { await history.refresh() }
                }
                .help("重新查询历史和撤销条件")
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("history.refresh")
            }
            if let file = history.selected {
                Toggle("仅显示「\(file.displayName)」的记录", isOn: $selectedOnly)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("history.selected")
            }
            Divider()
            if records.isEmpty {
                Text(history.busy ? "正在查询…" : history.records.isEmpty ? "暂无操作历史" : "没有匹配的记录")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(records) { match in
                            HistoryRow(history: history, record: match.record, items: match.items)
                            Divider()
                        }
                    }
                }
            }
            if let failure = history.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).lineLimit(2).help(failure)
                    .accessibilityIdentifier("history.failure")
            }
            HStack {
                Text("\(records.count) 条记录").foregroundStyle(.secondary)
                if history.busy { ProgressView().controlSize(.small) }
                if let status = history.status { Text(status).accessibilityIdentifier("history.status") }
                Spacer()
                if history.unresolved != nil {
                    Button("查看已提交任务") { Task { await history.confirm() } }
                }
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history.close")
            }
        }
        .padding(18)
        .frame(width: 570, height: 390)
        .disabled(history.busy)
        .interactiveDismissDisabled(history.busy)
        .task { await history.refresh() }
        .alert("\(history.confirmation?.verb ?? "")文件操作？", isPresented: Binding(
            get: { !history.busy && history.confirmation != nil },
            set: { if !$0 { history.confirmation = nil } }
        ), presenting: history.confirmation) { choice in
            Button("取消", role: .cancel) { history.confirmation = nil }
            Button("确认\(choice.verb)", role: .destructive) {
                Task { await history.confirm(choice) }
            }
        } message: { choice in
            Text(choice.explanation)
        }
        .alert("恢复旧内容？", isPresented: Binding(
            get: { !history.busy && history.safetyConfirmation != nil },
            set: { if !$0 { history.safetyConfirmation = nil } }
        ), presenting: history.safetyConfirmation) { choice in
            Button("取消", role: .cancel) { history.safetyConfirmation = nil }
            Button("确认恢复", role: .destructive) {
                Task { await history.restore(choice) }
            }
        } message: { choice in
            Text(choice.explanation)
        }
    }
}

private struct HistoryRow: View {
    let history: OperationHistory
    let record: FolioHistoryRecord
    let items: [FolioJobItemResult]
    @State private var checks: [FolioUndoAvailability] = []
    @State private var error: String?
    @State private var selected: Set<UInt64> = []
    @State private var expanded = false

    private func buttonTitle(_ choice: UndoChoice?) -> String {
        let verb = record.offersRedo ? "重做" : "撤销"
        guard record.job.items.count > 1 else { return verb + "…" }
        return verb + (selected.isEmpty ? "可用项" : "所选项") + " (\(choice?.items.count ?? 0))…"
    }

    var body: some View {
        let job = record.job
        let eligible = items.filter { $0.index < checks.count && checks[Int($0.index)].reason == .available }
        let chosen = selected.isEmpty ? eligible : eligible.filter { selected.contains($0.index) }
        let choice = UndoChoice.make(record, items: chosen, checks: checks)
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
            HStack {
                Text(record.title).fontWeight(.semibold)
                JobStateText(job: job)
                Text(record.time).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(buttonTitle(choice)) { history.confirmation = choice }
                    .disabled(choice == nil || history.unresolved != nil)
                    .accessibilityIdentifier(record.offersRedo ? "history.redo" : "history.undo")
            }
            if job.hasFailure { JobFailureText(message: job.failure) }
            if !expanded && job.items.count > 1 && items.contains(where: { $0.permissionsNotPreserved && !$0.didFail }) {
                PermissionNotice()
            }
            if items.isEmpty {
                Text(job.itemCounts).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            } else if job.items.count == 1, let item = items.first {
                details(item)
            } else {
                Button {
                    expanded.toggle()
                } label: {
                    Label("显示 \(items.count) 项 · 可撤销 \(eligible.count) 项",
                          systemImage: expanded ? "chevron.down" : "chevron.right")
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("history.items")
                .accessibilityValue(expanded ? "已展开" : "已收起")
                if expanded {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(items, id: \.index) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Toggle("选择\(item.displayTitle)", isOn: Binding(
                                    get: { selected.contains(item.index) },
                                    set: { value in
                                        if value { selected.insert(item.index) } else { selected.remove(item.index) }
                                    }
                                ))
                                .labelsHidden()
                                .accessibilityIdentifier("history.item.\(item.index)")
                                .disabled(item.index >= checks.count || checks[Int(item.index)].reason != .available)
                                details(item)
                            }
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .onChange(of: items.map(\.index)) { selected.removeAll() }
        .task(id: history.revision) {
            selected.removeAll()
            checks = []
            error = nil
            do {
                let result = try await history.localFiles.actions.historyChecks(record)
                if !Task.isCancelled { checks = result }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func details(_ item: FolioJobItemResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            JobItemDetails(item: item)
            if !item.hasOutput, let target = record.target(for: item) {
                Text("目标  \(target)").font(.footnote)
                    .lineLimit(1).truncationMode(.middle).help(target)
            }
            if item.index < checks.count {
                let reason = checks[Int(item.index)].reason
                HStack {
                    if reason != .available {
                        Text(reason.explanation).foregroundStyle(.secondary).font(.callout)
                            .accessibilityIdentifier("history.reason")
                    }
                    if item.state == .completed && (reason == .incomplete ||
                        [.saveEdit, .trash, .permanentDelete, .addToArchive, .removeFromArchive, .renameArchiveMember]
                        .contains(record.job.summary.kind)) {
                        Button("检查旧内容…") {
                            Task { await history.checkSafety(record, item: item) }
                        }
                        .disabled(history.unresolved != nil)
                        .accessibilityIdentifier("history.safetyCheck")
                    }
                }
            }
        }
    }
}

private struct DirectoryPolicy: View {
    let actions: FileOperations
    let directory: FolioLocation
    private struct Request: Equatable {
        let id = UUID()
        var days: UInt32?
    }

    @State private var request = Request()
    @State private var policy: FolioDirectoryHistory?
    @State private var days: UInt32?
    @State private var failure: String?
    @State private var busy = true
    @Environment(\.dismiss) private var dismiss

    private var message: String {
        if let failure { return failure }
        if let policy, !policy.inheritedFrom.isEmpty {
            let path = String(decoding: policy.inheritedFrom, as: UTF8.self)
            return "继承自 \(path)，保留 \(policy.retentionMillis / 86_400_000) 天"
        }
        return "更改仅影响今后的操作。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("目录安全历史", systemImage: "shield").font(.headline)
            Text(directory.address.jobPath).lineLimit(2).truncationMode(.middle)
                .textSelection(.enabled)
                .help(directory.address.jobPath)
            Text("默认只记录操作。在此目录及其子目录覆盖、删除或编辑文件前，尽量保存旧内容。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("旧内容保留期", selection: $days) {
                if days == nil {
                    Text(busy ? "正在读取…" : "未能读取").tag(nil as UInt32?)
                }
                Text("不单独启用").tag(Optional(UInt32(0)))
                ForEach([UInt32(7), 30, 90, 365], id: \.self) { day in
                    Text("\(day) 天").tag(Optional(day))
                }
            }
            .disabled(busy || days == nil)
            .accessibilityIdentifier("history.retention")
            Text(message)
                .font(.callout).foregroundStyle(failure == nil ? Color.secondary : .red)
                .lineLimit(2, reservesSpace: true).truncationMode(.middle).help(message)
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                    .disabled(busy && request.days != nil)
                Button("保存") {
                    busy = true
                    request = Request(days: days)
                }
                .disabled(busy || days == nil)
                .accessibilityIdentifier("history.savePolicy")
            }
        }
        .frame(width: 320)
        .padding()
        .interactiveDismissDisabled(busy && request.days != nil)
        .task(id: request) {
            failure = nil
            do {
                let current = try await actions.historyPolicy(directory, days: request.days)
                try Task.checkCancellation()
                policy = current
                days = current.inheritedFrom.isEmpty ? UInt32(clamping: current.retentionMillis / 86_400_000) : 0
                if request.days != nil { dismiss() }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            if !Task.isCancelled { busy = false }
        }
    }
}
