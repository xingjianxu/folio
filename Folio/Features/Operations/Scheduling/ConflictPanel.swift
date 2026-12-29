import SwiftUI
import UniformTypeIdentifiers

extension FolioJobSummary {
    func conflictQuery(_ conflict: FolioJobConflict) -> FolioConflictQuery {
        var query = FolioConflictQuery()
        query.instanceID = instanceID
        query.jobID = jobID
        query.conflictID = conflict.conflictID
        query.revision = revision
        return query
    }
}

private extension FolioConflictChoice {
    var title: String {
        switch self {
        case .skip: "跳过"
        case .keepBoth: "保留双方，自动改名"
        case .rename: "手动改名"
        case .replace: "替换已有文件"
        case .replaceIfOlder: "仅替换较旧的目标"
        case .replaceIfSmaller: "仅替换较小的目标"
        case .skipIfIdentical: "内容相同时跳过"
        case .mergeDirectories: "合并同名文件夹"
        default: "请选择处理方式"
        }
    }

    var replaces: Bool { self == .replace || self == .replaceIfOlder || self == .replaceIfSmaller }
}

/// Pin the displayed version. A watch update must never retarget a pending
/// confirmation to a different entry, even when the ordinal stays the same.
struct ConflictPanel: View {
    let monitor: JobMonitor
    @State var job: FolioJobSnapshot
    let close: () -> Void
    @State private var position = 0
    @State private var busy = false
    @State private var failure: String?

    private var current: FolioJobSnapshot? {
        monitor.jobs.first { $0.summary.jobID == job.summary.jobID && $0.summary.instanceID == job.summary.instanceID }
    }

    var body: some View {
        let items = job.conflicts
        VStack(spacing: 10) {
            HStack {
                Button("返回队列", systemImage: "chevron.left", action: close)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("backToJobs")
                Spacer()
                Text("\(job.operationName) · 冲突处理").font(.headline)
            }
            Divider()
            if busy {
                ProgressView().controlSize(.small)
            } else if monitor.source == nil {
                Text("任务信息暂不可用，请刷新。")
            } else if let failure {
                message(failure)
            } else if job.summary.state != .waiting, let current, current.summary.state != .waiting {
                Text("已提交决定 · \(current.stateDescription)")
                if let output = current.items.first(where: \.hasOutput) {
                    Text(verbatim: output.output.jobPath).textSelection(.enabled)
                }
            } else if job.summary.state == .running, let current, current.summary.state == .waiting,
                      current.conflicts == items {
                Button("继续处理剩余冲突（\(items.count)）") { show(current) }
            } else if current?.summary != job.summary {
                message("冲突状态已变化，请刷新后重新确认。")
            } else if items.indices.contains(position) {
                let item = items[position]
                HStack {
                    Button("上一项", systemImage: "chevron.left") { position -= 1 }
                        .disabled(position == 0)
                    Picker("待决项目", selection: $position) {
                        ForEach(items.indices, id: \.self) { index in
                            Text("\(index + 1)/\(items.count)  \(items[index].conflict.existing.displayName)").tag(index)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("pendingConflict")
                    Button("下一项", systemImage: "chevron.right") { position += 1 }
                        .disabled(position + 1 == items.count)
                        .accessibilityIdentifier("nextConflict")
                }
                .labelStyle(.iconOnly)
                ConflictEditor(monitor: monitor, query: job.summary.conflictQuery(item.conflict),
                               target: item.conflict.existing, submit: decide) { failure = $0 }
                    .id(item.conflict.conflictID)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .font(.body)
        .controlSize(.small)
    }

    private func message(_ text: String) -> some View {
        VStack(spacing: 12) {
            Label(text, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            Button("刷新冲突") {
                guard let source = monitor.source else { return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        let result = try await source.actions.job(job.summary)
                        guard monitor.source === source else { return }
                        monitor.submitted(result)
                        show(result)
                    } catch { failure = error.localizedDescription }
                }
            }
            .accessibilityIdentifier("refreshConflicts")
        }
    }

    private func decide(_ decision: FolioConflictDecision) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { show(try await monitor.decide(decision, in: job)) }
            catch { failure = error.localizedDescription }
        }
    }

    private func show(_ result: FolioJobSnapshot) {
        job = result
        failure = nil
        position = min(position, max(0, job.conflicts.count - 1))
    }
}

private struct ConflictEditor: View {
    let monitor: JobMonitor
    let query: FolioConflictQuery
    let target: FolioResource
    let submit: (FolioConflictDecision) -> Void
    let failed: (String) -> Void
    @State private var review: FolioConflictReview?
    @State private var choice = FolioConflictChoice.unspecified
    @State private var scope = FolioConflictDecision.Scope.item
    @State private var name = ""

    private var validName: Bool {
        !["", ".", "..", target.displayName].contains(name) && !name.contains("/") && !name.contains("\0")
    }

    var body: some View {
        Group {
            if let review {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .top, spacing: 10) {
                            details("来源", review.hasSource ? review.source : nil)
                            Divider()
                            details("已有目标", target)
                        }
                        Divider()
                        if review.suggestion != .unspecified {
                            Text("已保存的建议 · \(review.suggestion.title)").foregroundStyle(.secondary)
                        }
                        Picker("方式", selection: $choice) {
                            Text(FolioConflictChoice.unspecified.title).tag(FolioConflictChoice.unspecified)
                            ForEach(review.available, id: \.self) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("conflictChoice")
                        .onChange(of: choice) { scope = .item }
                        if choice == .rename {
                            TextField("新名称", text: $name)
                                .accessibilityIdentifier("conflictName")
                        } else {
                            Picker("范围", selection: $scope) {
                                Text("仅此项").tag(FolioConflictDecision.Scope.item)
                                Text("应用到剩余同类冲突").tag(FolioConflictDecision.Scope.remaining)
                                Text("仅此项并保存规则").tag(FolioConflictDecision.Scope.saveRule)
                            }
                            .accessibilityIdentifier("conflictScope")
                        }
                        if scope == .saveRule {
                            Text("同一目标文件夹、操作和项目类型，下次仍需确认。")
                        } else if scope == .remaining {
                            Text("仅限此任务中同一目标文件夹和相同类型的冲突。")
                            if choice.replaces {
                                Text("本次任务已写入的其他文件仍需逐项确认替换。")
                            }
                        }
                        if choice.replaces {
                            Text("替换将覆盖目标内容，无法撤销。").foregroundStyle(.red)
                        } else if choice == .mergeDirectories {
                            Text("保留目标独有项目，同名文件保留双方。合并无法撤销。")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button(choice.replaces ? "确认替换" : "确认处理",
                           role: choice.replaces ? .destructive : nil) {
                        var decision = FolioConflictDecision()
                        decision.query = query
                        decision.choice = choice
                        decision.scope = scope
                        if choice == .rename { decision.name = name }
                        submit(decision)
                    }
                    .disabled(!review.available.contains(choice) || (choice == .rename && !validName))
                    .accessibilityIdentifier("confirmConflict")
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            guard let source = monitor.source else { return }
            do {
                let result = try await source.actions.review(query)
                if !Task.isCancelled { review = result }
            } catch {
                if !Task.isCancelled { failed(error.localizedDescription) }
            }
        }
    }

    private func details(_ title: String, _ resource: FolioResource?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            if let resource {
                let path = resource.jobPath
                Text(verbatim: path).fontWeight(.medium)
                    .lineLimit(3).truncationMode(.middle).help(path)
                if resource.browserKind == .directory {
                    Text("文件夹")
                } else if let type = UTType(filenameExtension: (resource.displayName as NSString).pathExtension),
                          let description = type.localizedDescription {
                    Text(verbatim: description)
                }
                Text(resource.hasSizeBytes ? resource.sizeBytes.jobSize : "大小未知")
                if resource.hasModifiedUnixMillis {
                    Text(Date(timeIntervalSince1970: Double(resource.modifiedUnixMillis) / 1000)
                        .formatted(date: .abbreviated, time: .standard))
                } else {
                    Text("修改时间未知")
                }
            } else {
                Text("新建项目")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.footnote)
        .textSelection(.enabled)
    }
}
