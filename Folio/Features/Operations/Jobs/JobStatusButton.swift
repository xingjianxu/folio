import SwiftUI

struct JobStatusButton: View {
    let monitor: JobMonitor
    @State private var presented = false

    private var status: (title: String, symbol: String) {
        if monitor.source == nil { return ("任务离线", "bolt.slash") }
        if monitor.errorMessage != nil { return ("任务异常", "exclamationmark.triangle") }
        var pending = 0, waiting = 0, paused = 0, queued = 0, active = 0
        for job in monitor.jobs {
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
        if monitor.jobs.contains(where: \.needsAttention) { return ("任务异常", "exclamationmark.triangle") }
        if monitor.jobs.contains(where: \.hasPermissionWarning) { return ("权限提醒", "exclamationmark.triangle") }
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
        Button {
            presented.toggle()
        } label: {
            HStack(spacing: FolioVisualStyle.Spacing.small) {
                Image(systemName: label.symbol)
                Text(label.title)
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help("查看后台任务")
        .accessibilityLabel(label.title)
        .accessibilityIdentifier("jobStatus")
        .popover(isPresented: $presented, arrowEdge: .top) {
            JobPanel(monitor: monitor)
                .font(.body)
                .foregroundStyle(.primary)
                .frame(width: 392, height: 392)
                .task {
                    if monitor.errorMessage == nil { await monitor.refresh() }
                }
        }
    }
}

struct JobPanel: View {
    let monitor: JobMonitor
    var showsHeader = true
    var references: Set<SavedJob>?
    @State private var review: FolioJobSnapshot?

    var body: some View {
        if let review, references?.contains(SavedJob(review.summary)) ?? true {
            if review.recoveryPending {
                RecoveryPanel(monitor: monitor, job: review) { self.review = nil }
                    .id(monitor.subscriptionGeneration)
            } else {
                ConflictPanel(monitor: monitor, job: review) { self.review = nil }
            }
        } else {
            queue
        }
    }

    @ViewBuilder private var queue: some View {
        let jobs = references.map { ids in monitor.jobs.filter { ids.contains(SavedJob($0.summary)) } } ?? monitor.jobs
        VStack(spacing: 0) {
            if showsHeader {
                HStack {
                    Text("后台任务").font(.headline)
                    Spacer()
                    Button("刷新", systemImage: "arrow.clockwise") {
                        Task { await monitor.refresh() }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(monitor.source == nil)
                    .help("重新查询任务")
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
                QueueControls(queue: monitor.queue)
                Divider()
            }
            if jobs.isEmpty {
                Spacer()
                if monitor.source != nil && monitor.errorMessage == nil {
                    Text("暂无后台任务").foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(monitor.queue.ordered(jobs)) { row in
                            JobRow(job: row.job, row: row.entry, monitor: monitor) { review = row.job }
                            Divider()
                        }
                    }
                    .padding()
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
    let review: () -> Void
    @State private var expanded = false

    var body: some View {
        let conflicts = job.recoveryPending ? [] : job.conflicts
        let waiting = row.map { [.manual, .capacity, .device, .network, .locked].contains($0.phase) } ?? false
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
            HStack {
                Text(job.operationName).fontWeight(.semibold)
                if let first = job.items.first {
                    Text(first.hasOutput ? first.output.displayName : first.displayTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                JobStateText(job: job, queued: waiting && job.summary.state == .running)
                    .accessibilityIdentifier("jobState.\(job.summary.jobID)")
            }
            if job.summary.state == .running || job.summary.state == .paused {
                if job.summary.hasBytesTotal, job.summary.bytesTotal > 0 {
                    ProgressView(value: Double(job.summary.bytesDone), total: Double(job.summary.bytesTotal))
                } else if job.summary.state == .running && !waiting {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            if let progress = job.byteProgress {
                Text(progress).monospacedDigit().font(.footnote)
            }
            if !job.recoveryPending && (!job.items.isEmpty || job.summary.selectedCount > 0) {
                Text(job.itemCounts).foregroundStyle(.secondary).font(.footnote).monospacedDigit()
            }
            if job.recoveryPending {
                HStack {
                    Button("核对恢复项目", action: review)
                        .accessibilityIdentifier("reviewRecovery")
                        .disabled(monitor.source == nil || monitor.resolving.contains(job.summary.jobID))
                    control(.cancel, "取消任务", "jobCancel")
                }
                .controlSize(.small)
            } else if job.isTracking || !job.controls.isEmpty {
                HStack {
                    if job.summary.state == .paused {
                        control(.resume, "继续", "jobResume")
                    } else if job.summary.state == .running || job.summary.state == .queued {
                        control(.pause, "暂停", "jobPause")
                    }
                    if job.isTracking {
                        control(.cancel, "取消", "jobCancel")
                            .help("停止后续操作，保留已经完成的项目")
                    } else if job.controls.contains(.retryFailed) {
                        control(.retryFailed, "仅重试失败项", "jobRetryFailed")
                            .help("新建任务，仅重试未输出结果的失败项")
                    }
                }
                .controlSize(.small)
            }
            // A first rate sample or graph must not move the pause/cancel controls.
            if job.isTracking, let row {
                JobScheduling(queue: monitor.queue, row: row, paused: job.summary.state == .paused)
            }
            if job.hasFailure && !job.recoveryPending {
                JobFailureText(message: job.failure)
            }
            if job.summary.state == .waiting, !conflicts.isEmpty {
                Button("处理冲突（\(conflicts.count)）", action: review)
                    .accessibilityIdentifier("reviewConflicts")
                    .disabled(!monitor.canResolve(job))
            }
            // Keep the two safe shortcuts for a single conflict. Larger sets
            // are navigated in one review, without an unbounded stack of rows.
            if conflicts.count == 1, let item = conflicts.first {
                JobItemDetails(item: item)
                if job.summary.state == .waiting {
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
                    .controlSize(.small)
                    .disabled(!monitor.canResolve(job))
                }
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

    private func control(_ command: FolioJobControl, _ title: String, _ identifier: String) -> some View {
        Button(title) {
            Task { await monitor.control(command, in: job) }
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
