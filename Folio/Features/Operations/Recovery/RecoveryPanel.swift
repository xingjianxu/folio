import SwiftUI

extension FolioRecoveryEntry.State {
    var title: String {
        switch self {
        case .waitingForSource: "等待重连"
        case .canResume: "可继续"
        case .redoArchive: "需重做"
        default: "待重新确认"
        }
    }

    var guidance: String {
        switch self {
        case .waitingForSource: "来源或目标位置不可用。重新连接存储设备后，请再次核对。"
        case .canResume: "已核对来源、临时副本和目标位置。确认后只续传这一项。"
        case .redoArchive: "压缩包操作无法从中断位置继续。请核对已有结果，跳过此项后重新发起操作。"
        case .conflict: "原冲突决定已失效。请核对双方，跳过此项后重新发起操作并选择冲突处理方式。"
        case .overwrite: "替换授权已失效。请核对当前目标，跳过此项后重新发起并确认替换。"
        case .delete: "删除授权已失效。请核对原件，仍需删除时请重新选择文件并确认。"
        case .moveSourceRemoval: "已验证副本，原件仍在来源位置。若要移除原件，请在来源位置重新选择并确认删除。"
        default: "无法确认这一步是否完成。请核对实际文件，跳过此项后再决定是否重新操作。"
        }
    }
}

private extension FolioRecoveryEntry {
    var targetPath: String { String(decoding: target, as: UTF8.self) }
    var name: String {
        let path = hasSource ? source.jobPath : targetPath
        return path.isEmpty ? "项目 \(index + 1)" : (path as NSString).lastPathComponent
    }
}

/// Keep decisions pinned to the reviewed entry, including its observed file version.
/// A new subscription replaces this view and performs a fresh read.
struct RecoveryPanel: View {
    let monitor: JobMonitor
    @State var job: FolioJobSnapshot
    let close: () -> Void
    @State private var review: FolioRecoveryReview?
    @State private var reviewedGeneration = 0
    @State private var position = 0
    @State private var busy = false
    @State private var failure: String?

    private var current: FolioJobSnapshot? {
        monitor.jobs.first { SavedJob($0.summary) == SavedJob(job.summary) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button("返回队列", systemImage: "chevron.left", action: close)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("backToJobs")
                Spacer()
                Text("\(job.operationName) · 恢复核对").font(.headline)
            }
            Divider()
            if monitor.source == nil {
                Label("任务信息暂不可用，请重新核对。", systemImage: "bolt.slash")
            } else if busy {
                ProgressView("正在核对…")
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                refreshButton
            } else if let current, !current.recoveryPending {
                Text("任务状态已更新 · \(current.stateDescription)")
            } else if current?.summary != job.summary {
                Text("任务已变化，请重新核对。")
                refreshButton
            } else if let review, review.entries.indices.contains(position) {
                let items = review.entries
                let entry = items[position]
                HStack {
                    Button("上一项", systemImage: "chevron.left") { position -= 1 }
                        .disabled(position == 0)
                    Picker("待核对项目", selection: $position) {
                        ForEach(items.indices, id: \.self) { i in
                            Text("\(i + 1)/\(items.count)  \(items[i].name)").tag(i)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("pendingRecovery")
                    Button("下一项", systemImage: "chevron.right") { position += 1 }
                        .disabled(position + 1 == items.count)
                        .accessibilityIdentifier("nextRecovery")
                }
                .labelStyle(.iconOnly)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.state.title).font(.headline).accessibilityIdentifier("recoveryState")
                        if entry.hasSource { pathLine("来源", entry.source.jobPath) }
                        if !entry.target.isEmpty { pathLine("目标", entry.targetPath) }
                        Text(entry.state.guidance)
                        if entry.state == .canResume && job.summary.kind == .move {
                            Text("复制完成后会保留原件，删除原件仍需确认。")
                        }
                        Text("跳过仅结束此项，保留现有文件和临时副本。")
                            .foregroundStyle(.secondary).font(.footnote)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    refreshButton
                    Spacer()
                    Button("跳过此项") { submit(.skip, entry, review) }
                        .accessibilityIdentifier("skipRecovery")
                    if entry.state == .canResume {
                        Button("确认继续此项") { submit(.resume, entry, review) }
                            .accessibilityIdentifier("resumeRecovery")
                    }
                }
                .disabled(monitor.resolving.contains(job.summary.jobID))
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .padding(14)
        .task { await refresh() }
    }

    private func pathLine(_ title: String, _ path: String) -> some View {
        Text("\(title)  \(path)").font(.footnote)
            .lineLimit(2).truncationMode(.middle).help(path).textSelection(.enabled)
    }

    private var refreshButton: some View {
        Button("重新核对", systemImage: "arrow.clockwise") { Task { await refresh() } }
            .accessibilityIdentifier("refreshRecovery")
    }

    private func refresh() async {
        guard let source = monitor.source, !busy else { return }
        let generation = monitor.subscriptionGeneration
        busy = true
        failure = nil
        review = nil
        defer { busy = false }
        do {
            let latest = try await source.actions.job(job.summary)
            guard generation == monitor.subscriptionGeneration, !Task.isCancelled else { return }
            monitor.submitted(latest)
            job = latest
            guard latest.recoveryPending else { return }
            let updated = try await source.actions.recovery(latest.summary)
            guard generation == monitor.subscriptionGeneration, !Task.isCancelled else { return }
            position = min(position, updated.entries.count - 1)
            reviewedGeneration = generation
            review = updated
        } catch { failure = error.localizedDescription }
    }

    private func submit(_ choice: FolioRecoveryDecision.Choice, _ entry: FolioRecoveryEntry,
                        _ review: FolioRecoveryReview) {
        guard !busy else { return }
        busy = true
        let generation = reviewedGeneration
        var decision = FolioRecoveryDecision()
        decision.query = review.query
        decision.entry = entry
        decision.choice = choice
        Task {
            do {
                let result = try await monitor.decideRecovery(decision, in: job, generation: generation)
                busy = false
                if result.recoveryPending {
                    await refresh()
                } else {
                    close()
                }
            } catch {
                failure = error.localizedDescription
                self.review = nil
                busy = false
            }
        }
    }
}
