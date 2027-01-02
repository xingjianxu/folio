import SwiftUI

struct JobStatusButton: View {
    let monitor: JobMonitor
    let panel: BottomPanel

    private var status: (title: String, symbol: String) {
        if monitor.source == nil { return ("任务离线", "bolt.slash") }
        if monitor.errorMessage != nil { return ("任务异常", "exclamationmark.triangle") }
        var pending = 0, waiting = 0, paused = 0, queued = 0, active = 0
        let jobs = monitor.panelJobs
        for job in jobs {
            if job.recoveryPending { pending += 1 }
            if job.isTracking { active += 1 }
            switch job.summary.state {
            case .waiting: waiting += 1
            case .paused: paused += 1
            case .queued: queued += 1
            default: break
            }
        }
        if pending > 0 { return ("待恢复 \(pending)", "arrow.clockwise.circle") }
        if waiting > 0 { return ("等待决定 \(waiting)", "exclamationmark.circle") }
        if paused > 0 { return ("已暂停 \(paused)", "pause.circle") }
        if active > 0, queued == active { return ("排队中 \(queued)", "list.number") }
        if active > 0 { return ("进行中 \(active)", "arrow.triangle.2.circlepath") }
        if jobs.contains(where: \.needsAttention) { return ("任务异常", "exclamationmark.triangle") }
        if jobs.contains(where: \.hasPermissionWarning) { return ("权限提醒", "exclamationmark.triangle") }
        return ("后台任务", "list.bullet.rectangle")
    }

    var body: some View {
        #if os(macOS)
        let unread = MacInbox.shared.inbox.page.unreadCount
        Button {
            MacInbox.shared.showList()
        } label: {
            HStack(spacing: FolioVisualStyle.Spacing.small) {
                Image(systemName: unread > 0 ? "bell.badge" : "bell")
                if unread > 0 { Text(unread > 99 ? "99+" : String(unread)).monospacedDigit() }
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help("消息中心")
        .accessibilityLabel("消息中心，\(unread) 条未读")
        .accessibilityIdentifier("inboxButton")
        #endif
        let label = status
        Button(label.title, systemImage: label.symbol) {
            panel.showsJobs.toggle()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(panel.showsJobs ? Color.accentColor : .secondary)
        .fixedSize()
        .help((panel.showsJobs ? "收起后台任务" : "显示后台任务") +
              (label.title == "后台任务" ? "" : " · " + label.title))
        .accessibilityLabel(label.title)
        .accessibilityIdentifier("jobStatus")
    }
}

struct JobPanel: View {
    let monitor: JobMonitor
    var showsHeader = true
    var references: Set<SavedJob>?
    var collapse: (() -> Void)?
    @State private var review: FolioJobSnapshot?

    var body: some View {
        if let collapse {
            VStack(spacing: 0) {
                dockHeader(collapse: collapse)
                Divider()
                queue
            }
            // A short Dock cannot fit both the review details and its confirmation controls.
            .sheet(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
                if let review {
                    editor(review)
                        .frame(width: 460, height: 420)
                        .modifier(FolioThemeModifier())
                }
            }
        } else if let review, references?.contains(SavedJob(review.summary)) ?? true {
            editor(review)
        } else {
            queue
        }
    }

    @ViewBuilder private func editor(_ job: FolioJobSnapshot) -> some View {
        if job.recoveryPending {
            RecoveryPanel(monitor: monitor, job: job) { review = nil }
                .id(monitor.subscriptionGeneration)
        } else {
            ConflictPanel(monitor: monitor, job: job) { review = nil }
        }
    }

    private var refreshButton: some View {
        Button("刷新", systemImage: "arrow.clockwise") {
            Task { await monitor.refresh() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .disabled(monitor.source == nil)
        .help("重新查询任务")
    }

    private func historyControls(compact: Bool, narrow: Bool = false) -> some View {
        @Bindable var monitor = monitor
        return HStack(spacing: 8) {
            Toggle(narrow ? "隐藏完成" : "隐藏完成任务", isOn: $monitor.hidesCompleted)
                .toggleStyle(.checkbox)
                .accessibilityLabel("隐藏完成任务")
                .accessibilityIdentifier("jobsHideCompleted")
                .help("勾选时显示进行中、待恢复和出错的任务。取消勾选可查看最近的任务记录。")
            Button {
                Task { await monitor.clearHistory() }
            } label: {
                if compact {
                    Image(systemName: "trash").accessibilityLabel("清空历史记录")
                } else {
                    Text("清空历史记录")
                }
            }
            .buttonStyle(.borderless)
            .disabled(!monitor.canClearHistory)
            .accessibilityIdentifier("clearJobHistory")
            .help("清空后台任务面板的已结束记录，保留操作历史和消息")
        }
        .font(.footnote)
        .controlSize(.small)
        .fixedSize()
    }

    private func dockHeader(collapse: @escaping () -> Void) -> some View {
        ViewThatFits(in: .horizontal) {
            dockControls(collapse: collapse, compact: false)
            dockControls(collapse: collapse, compact: true)
            dockControls(collapse: collapse, compact: true, narrow: true)
        }
        .font(.callout)
        .padding(.horizontal, 7)
        .frame(height: 30)
        .background(.bar)
    }

    private func dockControls(collapse: @escaping () -> Void, compact: Bool, narrow: Bool = false) -> some View {
        HStack(spacing: narrow ? 5 : 8) {
            if !narrow {
                Label("后台任务", systemImage: "list.bullet.rectangle")
                    .fontWeight(.semibold)
                    .fixedSize()
            }
            Spacer(minLength: 0)
            historyControls(compact: compact, narrow: narrow)
            if monitor.source != nil, let snapshot = monitor.queue.snapshot {
                QueueButtons(queue: monitor.queue, snapshot: snapshot, compact: compact)
                    .font(.footnote)
                    .controlSize(.small)
                    .fixedSize()
            }
            refreshButton
            Button("收起后台任务", systemImage: "chevron.down", action: collapse)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("collapseJobs")
                .help("收起后台任务，文件操作继续执行")
        }
    }

    @ViewBuilder private var queue: some View {
        let jobs = references.map { ids in monitor.jobs.filter { ids.contains(SavedJob($0.summary)) } }
            ?? (showsHeader ? monitor.visibleJobs : monitor.jobs)
        VStack(spacing: 0) {
            if showsHeader && collapse == nil {
                HStack {
                    Text("后台任务").font(.headline)
                    Spacer()
                    historyControls(compact: true)
                    refreshButton
                }
                .padding()
                Divider()
            }
            if monitor.source == nil {
                Label("任务列表暂不可用。", systemImage: "bolt.slash")
                    .padding()
            } else if let message = monitor.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .padding()
            }
            if monitor.source != nil {
                QueueControls(queue: monitor.queue, docked: collapse != nil)
                if collapse == nil { Divider() }
            }
            if jobs.isEmpty {
                Spacer()
                if monitor.source != nil && monitor.errorMessage == nil {
                    Text(showsHeader && monitor.hidesCompleted && !monitor.panelJobs.isEmpty
                         ? "暂无进行中或出错的任务" : "暂无后台任务").foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                GeometryReader { geometry in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: collapse == nil ? 12 : 7) {
                            ForEach(monitor.queue.ordered(jobs)) { row in
                                JobRow(job: row.job, row: row.entry, monitor: monitor,
                                       dockWidth: collapse == nil ? nil : geometry.size.width) {
                                    review = row.job
                                }
                                Divider()
                            }
                        }
                        .padding(collapse == nil ? 16 : 9)
                    }
                }
            }
        }
        .task(id: monitor.source.map(ObjectIdentifier.init)) {
            while !Task.isCancelled, monitor.source != nil {
                await monitor.queue.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct JobRow: View {
    let job: FolioJobSnapshot
    let row: FolioQueueEntry?
    let monitor: JobMonitor
    let dockWidth: CGFloat?
    let review: () -> Void
    @State private var expanded = false

    private var docked: Bool { dockWidth != nil }

    private var waiting: Bool {
        row.map { [.manual, .capacity, .device, .network, .locked].contains($0.phase) } ?? false
    }

    var body: some View {
        let conflicts = job.recoveryPending ? [] : job.conflicts
        let transferring = job.summary.state == .running || job.summary.state == .paused
        let inlineProgress = transferring && (dockWidth ?? 0) >= 480
        let stackControls = docked && (dockWidth ?? 0) < 300
        VStack(alignment: .leading, spacing: docked ? 5 : FolioVisualStyle.Spacing.medium) {
            HStack(spacing: 6) {
                Text(job.operationName).fontWeight(.semibold).lineLimit(1)
                    .layoutPriority(1)
                if let first = job.items.first {
                    Text(first.hasOutput ? first.output.displayName : first.displayTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if inlineProgress {
                    VStack(spacing: 3) {
                        progressBar
                        progressText
                    }
                    .frame(width: 190)
                    .padding(.horizontal, 8)
                }
                if !stackControls { stateAndControls }
            }
            if stackControls {
                HStack { stateAndControls }
            }
            if job.recoveryPending {
                HStack {
                    Button("核对恢复项目", action: review)
                        .accessibilityIdentifier("reviewRecovery")
                        .disabled(monitor.source == nil || monitor.resolving.contains(job.summary.jobID))
                    if !docked || !job.isTracking { control(.cancel, "取消任务", "jobCancel") }
                }
                .controlSize(.small)
            } else if job.isTracking && !docked {
                transport
            } else if !job.isTracking && job.controls.contains(.retryFailed) {
                control(.retryFailed, "仅重试失败项", "jobRetryFailed")
                    .controlSize(.small)
                    .help("新建任务，仅重试未输出结果的失败项")
            }
            if job.summary.state == .waiting, !conflicts.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack { conflictActions(conflicts) }
                    VStack(alignment: .leading) { conflictActions(conflicts) }
                }
                .controlSize(.small)
                .disabled(!monitor.canResolve(job))
            }
            if !inlineProgress {
                progressBar
                progressText
            }
            if !job.recoveryPending && (!job.items.isEmpty || job.summary.selectedCount > 0) {
                Text(job.itemCounts).foregroundStyle(.secondary).font(.footnote).monospacedDigit()
            }
            if job.isTracking, let row {
                JobScheduling(queue: monitor.queue, row: row, paused: job.summary.state == .paused)
            }
            if job.hasFailure && !job.recoveryPending {
                JobFailureText(message: job.failure)
            }
            if conflicts.count == 1, let item = conflicts.first {
                JobItemDetails(item: item)
            }
            ForEach(job.items.filter { !$0.hasConflict && $0.didFail }, id: \.index) { item in
                JobItemDetails(item: item)
            }
            let other = job.items.filter { !$0.hasConflict && !$0.didFail }
            if !other.isEmpty && !job.recoveryPending {
                if !expanded && other.contains(where: \.permissionsNotPreserved) { PermissionNotice() }
                DisclosureGroup("查看分项结果（\(other.count)）", isExpanded: $expanded) {
                    ForEach(other, id: \.index) { item in
                        JobItemDetails(item: item)
                    }
                }
                .font(.footnote)
            }
        }
    }

    @ViewBuilder private var stateAndControls: some View {
        JobStateText(job: job, queued: waiting && job.summary.state == .running)
            .accessibilityIdentifier("jobState.\(job.summary.jobID)")
        if docked && job.isTracking { transport }
    }

    @ViewBuilder private var progressBar: some View {
        if job.summary.state == .running || job.summary.state == .paused {
            if job.summary.hasBytesTotal, job.summary.bytesTotal > 0 {
                ProgressView(value: Double(job.summary.bytesDone), total: Double(job.summary.bytesTotal))
            } else if job.summary.state == .running && !waiting {
                ProgressView().progressViewStyle(.linear)
            }
        }
    }

    @ViewBuilder private var progressText: some View {
        if let progress = job.byteProgress {
            HStack {
                Text(progress)
                if docked, job.summary.hasBytesTotal, job.summary.bytesTotal > 0 {
                    Text(Double(job.summary.bytesDone) / Double(job.summary.bytesTotal),
                         format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit().font(.footnote)
        }
    }

    @ViewBuilder private func conflictActions(_ conflicts: [FolioJobItemResult]) -> some View {
        Button("处理冲突（\(conflicts.count)）", action: review)
            .accessibilityIdentifier("reviewConflicts")
        if conflicts.count == 1, let item = conflicts.first {
            HStack {
                Button("跳过") {
                    Task { await monitor.resolve(item.conflict, in: job, decision: .skip) }
                }
                .accessibilityIdentifier("skipConflict.\(item.index)")
                Button("保留双方") {
                    Task { await monitor.resolve(item.conflict, in: job, decision: .keepBoth) }
                }
                .help("自动为新副本改名，保留已有项目")
                .accessibilityIdentifier("keepBoth.\(item.index)")
            }
        }
    }

    private var transport: some View {
        HStack {
            if !job.recoveryPending {
                if job.summary.state == .paused {
                    control(.resume, "继续", "jobResume", icon: "play.circle")
                } else if job.summary.state == .running || job.summary.state == .queued {
                    control(.pause, "暂停", "jobPause", icon: "pause.circle")
                }
            }
            control(.cancel, "取消", "jobCancel", icon: "stop.circle")
                .help("停止后续操作，保留已经完成的项目")
        }
        .controlSize(.small)
        .fixedSize()
    }

    private func control(_ command: FolioJobControl, _ title: String, _ identifier: String,
                         icon: String? = nil) -> some View {
        let action: () -> Void = { Task { await monitor.control(command, in: job) } }
        return Group {
            if docked, let icon {
                Button(title, systemImage: icon, action: action)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.system(size: 16))
                    .help(title)
            } else {
                Button(title, action: action)
            }
        }
        .disabled(!monitor.canControl(command, in: job))
        .accessibilityIdentifier("\(identifier).\(job.summary.jobID)")
    }
}

struct JobStateText: View {
    let job: FolioJobSnapshot
    var queued = false

    var body: some View {
        Text(queued ? "排队中" : job.stateDescription)
            .fontWeight(.medium)
            .foregroundStyle(job.needsAttention ? Color.red : .primary)
            .fixedSize()
    }
}

struct PermissionNotice: View {
    var body: some View {
        Label {
            Text("副本的读写或执行权限与原文件不同")
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct JobFailureText: View {
    let message: String
    var index: UInt64?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FolioVisualStyle.Spacing.medium) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
            Text(message)
                .accessibilityIdentifier(index.map { "jobItemError.\($0)" } ?? "jobError")
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .font(.footnote)
    }
}

struct JobItemDetails: View {
    let item: FolioJobItemResult

    var body: some View {
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.small) {
            if !item.hasConflict {
                Text("\(item.state.statusText) · \(item.displayTitle)").fontWeight(.medium)
                    .lineLimit(1).truncationMode(.middle)
            }
            if let path = item.sourcePath {
                pathLine("来源", path)
                if item.hasConflict && item.hasBytesTotal {
                    Text(item.bytesTotal.jobSize).foregroundStyle(.secondary)
                }
            }
            if item.hasConflict {
                let existing = item.conflict.existing
                pathLine("已有", existing.jobPath)
                if !existing.jobAttributes.isEmpty {
                    Text(existing.jobAttributes).foregroundStyle(.secondary)
                }
            }
            if item.hasOutput { pathLine("结果", item.output.jobPath) }
            if item.permissionsNotPreserved && !item.didFail { PermissionNotice() }
            if item.hasFailure {
                JobFailureText(message: item.failure, index: item.index)
            }
        }
        .font(.footnote)
        .textSelection(.enabled)
        .padding(.vertical, FolioVisualStyle.Spacing.small)
    }

    private func pathLine(_ title: String, _ path: String) -> some View {
        HStack(spacing: FolioVisualStyle.Spacing.medium) {
            Text(title).foregroundStyle(.secondary).fixedSize()
            Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path)
        }
        .accessibilityElement(children: .combine)
    }
}
