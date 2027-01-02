import SwiftUI

struct JobStatusButton: View {
    let monitor: JobMonitor
    let panel: BottomPanel

    private var status: (title: String, symbol: String) {
        if monitor.source == nil { return ("任务离线", "bolt.slash") }
        if monitor.errorMessage != nil { return ("任务异常", "exclamationmark.triangle") }
        var pending = 0, waiting = 0, paused = 0, queued = 0, active = 0, verifying = 0
        let jobs = monitor.panelJobs
        for job in jobs {
            if job.recoveryPending { pending += 1 }
            if job.isTracking { active += 1 }
            if job.isVerifying { verifying += 1 }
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
        if active > 0, verifying == active { return ("校验中 \(verifying)", "checkmark.shield") }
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
                        LazyVStack(alignment: .leading, spacing: collapse == nil ? 12 : 0) {
                            ForEach(monitor.queue.ordered(jobs)) { row in
                                JobRow(job: row.job, row: row.entry, monitor: monitor,
                                       dockWidth: collapse == nil ? nil : geometry.size.width) {
                                    review = row.job
                                }
                                Divider().padding(.leading, collapse == nil ? 0 : 42)
                            }
                        }
                        .padding(collapse == nil ? 16 : 6)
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

    private var conflicts: [FolioJobItemResult] { job.recoveryPending ? [] : job.conflicts }
    private var otherItems: [FolioJobItemResult] {
        job.recoveryPending ? [] : job.items.filter { !$0.hasConflict && !$0.didFail }
    }
    private var transferring: Bool { job.summary.state == .running || job.summary.state == .paused }

    private var scheduling: JobScheduling? {
        guard job.isTracking, let row else { return nil }
        return JobScheduling(queue: monitor.queue, row: row, paused: job.summary.state == .paused,
                             verifying: job.summary.verification != nil, compact: docked)
    }

    private var showsWaitingReason: Bool { waiting && job.summary.state != .paused }

    var body: some View {
        if let dockWidth {
            dockRow(width: dockWidth)
        } else {
            standardRow
        }
    }

    private var standardRow: some View {
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
            HStack(spacing: 6) {
                Text(job.operationName).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                if let name = itemName {
                    Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                state
            }
            attentionActions
            if job.recoveryPending {
                control(.cancel, "取消任务", "jobCancel").controlSize(.small)
            } else if job.isTracking {
                transport
            }
            progressBar
            progressText
            if !job.recoveryPending { itemCounts }
            scheduling
            attentionDetails
            if !otherItems.isEmpty {
                DisclosureGroup("查看分项结果（\(otherItems.count)）", isExpanded: $expanded) {
                    itemDetails
                }
                .font(.footnote)
            }
        }
    }

    private func dockRow(width: CGFloat) -> some View {
        let wide = width >= 690
        let stacksTitle = width < 300
        return HStack(alignment: .top, spacing: 7) {
            disclosure
            Image(systemName: operationIcon)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 20, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                if wide {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            title
                            metadata
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            if showsWaitingReason, let scheduling {
                                scheduling.phase.font(.footnote)
                            } else if transferring {
                                byteBar
                                progressText
                            } else if actionsFitInColumn {
                                attentionActions
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            } else if showsWideByteText {
                                progressText
                            }
                        }
                        .frame(width: 178, alignment: .leading)
                        dockState.frame(width: 80, alignment: .leading)
                        dockActions
                    }
                    .frame(minHeight: 40)
                } else {
                    if stacksTitle { title }
                    HStack(spacing: 5) {
                        if !stacksTitle { title }
                        Spacer(minLength: 0)
                        dockState
                        dockActions
                    }
                    .frame(minHeight: 24)
                    HStack(spacing: 8) {
                        metadata
                        Spacer(minLength: 0)
                        if showsWaitingReason, let scheduling {
                            scheduling.phase.font(.footnote).fixedSize()
                        } else if transferring {
                            byteBar.frame(width: stacksTitle ? 72 : 108)
                        }
                    }
                }
                if !wide || !actionsFitInColumn { attentionActions }
                if let scheduling {
                    if !conflicts.isEmpty { scheduling }
                    scheduling.limits.font(.footnote)
                }
                attentionDetails
                if expanded {
                    if !wide || !showsWideByteText { progressText }
                    scheduling?.speedDetails
                    itemDetails
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background {
            if job.recoveryPending || !conflicts.isEmpty {
                RoundedRectangle(cornerRadius: 5).fill(Color.orange.opacity(0.08))
            }
        }
    }

    private var showsWideByteText: Bool {
        !showsWaitingReason && (transferring || (!actionsFitInColumn && !job.isActive && conflicts.isEmpty))
    }

    private var actionsFitInColumn: Bool {
        job.recoveryPending || conflicts.count > 1 || (!job.isActive && job.controls.contains(.retryFailed))
    }

    private var operationIcon: String {
        switch job.summary.kind {
        case .copy: "doc.on.doc"
        case .move, .moveToNewDirectory: "folder"
        case .createArchive, .addToArchive, .removeFromArchive, .renameArchiveMember: "doc.zipper"
        case .trash, .permanentDelete: "trash"
        default: "doc"
        }
    }

    private var disclosure: some View {
        Button {
            expanded.toggle()
        } label: {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(expanded ? "收起任务详情" : "查看任务详情")
        .accessibilityLabel(expanded ? "收起任务详情" : "查看任务详情")
        .opacity(otherItems.isEmpty && job.byteProgress == nil ? 0 : 1)
        .disabled(otherItems.isEmpty && job.byteProgress == nil)
        .accessibilityHidden(otherItems.isEmpty && job.byteProgress == nil)
        .frame(width: 10, height: 24)
    }

    private var itemName: String? {
        guard let first = job.items.first else { return nil }
        return first.hasOutput ? first.output.displayName : first.displayTitle
    }

    private var title: some View {
        HStack(spacing: 6) {
            Text(job.operationName)
                .foregroundStyle(job.items.isEmpty ? .primary : .secondary)
                .font(job.items.isEmpty ? .callout.weight(.semibold) : .footnote)
                .lineLimit(1)
            if let name = itemName {
                Text(name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(name)
            }
        }
    }

    @ViewBuilder private var itemCounts: some View {
        if !job.itemCounts.isEmpty {
            Text(job.itemCounts).foregroundStyle(.secondary).font(.footnote).monospacedDigit()
        }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            if conflicts.count > 1 {
                Text("目标位置已有 \(conflicts.count) 个同名项目")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if !job.recoveryPending {
                itemCounts.lineLimit(1)
                if !job.itemCounts.isEmpty && scheduling != nil {
                    Text("·").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            if conflicts.isEmpty { scheduling.layoutPriority(1) }
        }
    }

    private var state: some View {
        JobStateText(job: job, queued: waiting && job.summary.state == .running)
            .accessibilityIdentifier("jobState.\(job.summary.jobID)")
    }

    private var dockState: some View {
        let tone: Color = if job.needsAttention { .red }
        else if job.recoveryPending || job.summary.state == .waiting { .orange }
        else if job.summary.state == .succeeded { .green }
        else if job.summary.state == .running && !waiting { .accentColor }
        else { .secondary }
        return HStack(spacing: 4) {
            Circle().fill(tone).frame(width: 5, height: 5).accessibilityHidden(true)
            state.foregroundStyle(tone)
        }
        .font(.footnote)
        .fixedSize()
    }

    private var dockActions: some View {
        HStack(spacing: 6) {
            if job.isActive {
                transport
            } else {
                Button("移除此条记录", systemImage: "xmark.circle.fill") {
                    Task { await monitor.removeHistory(job) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .font(.system(size: 15))
                .help("移除此条记录")
                .disabled(monitor.source == nil || monitor.resolving.contains(job.summary.jobID))
                .accessibilityIdentifier("removeJobHistory.\(job.summary.jobID)")
            }
        }
        .frame(width: 42, alignment: .trailing)
    }

    private var byteBar: some View {
        let fraction: Double? = if let verification = job.summary.verification {
            verification.bytesTotal > 0 ? min(1, Double(verification.bytesDone) / Double(verification.bytesTotal)) : nil
        } else if job.summary.hasBytesTotal, job.summary.bytesTotal > 0 {
            min(1, Double(job.summary.bytesDone) / Double(job.summary.bytesTotal))
        } else {
            nil
        }
        return HStack(spacing: 6) {
            progressBar.controlSize(.small)
                .tint(job.summary.state == .paused ? Color.secondary : Color.accentColor)
            if let fraction {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(job.summary.state == .paused ? Color.secondary : Color.accentColor)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder private var attentionActions: some View {
        if job.recoveryPending {
            Button("核对恢复项目", action: review)
                .accessibilityIdentifier("reviewRecovery")
                .disabled(monitor.source == nil || monitor.resolving.contains(job.summary.jobID))
                .controlSize(.small)
        } else if job.summary.state == .waiting, !conflicts.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack { conflictActions(conflicts) }
                VStack(alignment: .leading) { conflictActions(conflicts) }
            }
            .controlSize(.small)
            .disabled(!monitor.canResolve(job))
        } else if !job.isTracking && job.controls.contains(.retryFailed) {
            control(.retryFailed, "仅重试失败项", "jobRetryFailed")
                .controlSize(.small)
                .help("新建任务，仅重试未输出结果的失败项")
        }
    }

    @ViewBuilder private var attentionDetails: some View {
        if job.hasFailure && !job.recoveryPending {
            JobFailureText(message: job.failure)
        }
        if conflicts.count == 1, let item = conflicts.first {
            JobItemDetails(item: item)
        }
        ForEach(job.itemFailures.filter { !$0.hasConflict }, id: \.index) { item in
            JobItemDetails(item: item)
        }
        if !expanded && otherItems.contains(where: \.permissionsNotPreserved) { PermissionNotice() }
    }

    private var itemDetails: some View {
        ForEach(otherItems, id: \.index) { item in
            JobItemDetails(item: item)
        }
    }

    @ViewBuilder private var progressBar: some View {
        if job.summary.state == .running || job.summary.state == .paused {
            if let verification = job.summary.verification {
                if verification.bytesTotal > 0 {
                    ProgressView(value: Double(min(verification.bytesDone, verification.bytesTotal)),
                                 total: Double(verification.bytesTotal))
                } else if job.summary.state == .running && !waiting {
                    ProgressView().progressViewStyle(.linear)
                }
            } else if job.summary.hasBytesTotal, job.summary.bytesTotal > 0 {
                ProgressView(value: Double(min(job.summary.bytesDone, job.summary.bytesTotal)),
                             total: Double(job.summary.bytesTotal))
            } else if job.summary.state == .running && !waiting {
                ProgressView().progressViewStyle(.linear)
            }
        }
    }

    @ViewBuilder private var progressText: some View {
        if let progress = job.byteProgress {
            Text(progress).monospacedDigit().font(.footnote).foregroundStyle(.secondary)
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
        HStack(spacing: 6) {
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
            .foregroundStyle(job.needsAttention ? AnyShapeStyle(Color.red) : AnyShapeStyle(.foreground))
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
                Text("\(item.displayStatusText) · \(item.displayTitle)").fontWeight(.medium)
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
