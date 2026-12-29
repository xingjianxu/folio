import Foundation
import Observation

extension FolioHistoryRecord {
    var time: String {
        guard hasFinishedUnixMillis else { return "时间未知" }
        return Date(timeIntervalSince1970: Double(finishedUnixMillis) / 1000)
            .formatted(date: .numeric, time: .standard)
    }

    var offersRedo: Bool { job.summary.hasHistoryStep && !job.summary.historyStep.redo }

    var title: String {
        guard job.summary.hasHistoryStep else { return job.operationName }
        if job.summary.kind == .trash { return "撤销复制 · 移入废纸篓" }
        if job.summary.kind == .restore { return "重做复制 · 还原副本" }
        return (offersRedo ? "撤销" : "重做") + " · " + job.operationName
    }

    func target(for item: FolioJobItemResult) -> String? {
        if item.hasOutput { return item.output.jobPath }
        return targets[item.index].map { String(decoding: $0, as: UTF8.self) }
    }

    /// An empty result can still be a matching job whose ordinary rows were
    /// omitted from a compact snapshot. Only nil excludes the record from history.
    func matchingItems(_ query: String, file: FolioResourceID?) -> [FolioJobItemResult]? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesJob = term.isEmpty || time.localizedStandardContains(term)
            || title.localizedStandardContains(term)
        if matchesJob && file == nil { return job.items }
        let matches = job.items.filter { item in
            if let file, !(item.hasSource && item.source.id == file || item.hasOutput && item.output.id == file) {
                return false
            }
            return matchesJob || item.sourcePath?.localizedStandardContains(term) == true
                || target(for: item)?.localizedStandardContains(term) == true
        }
        return matches.isEmpty ? nil : matches
    }
}

/// Each confirmed item is an independent job. Only immutable history
/// keys and fresh request IDs cross the write boundary.
struct UndoChoice: Identifiable {
    let record: FolioHistoryRecord
    let items: [FolioJobItemResult]
    let inverse: FolioActionKind
    var id: String { record.job.summary.jobID }
    var verb: String { record.offersRedo ? "重做" : "撤销" }

    var explanation: String {
        if items.count > 1 {
            let names = items.prefix(4).map { "「" + $0.displayTitle + "」" }.joined(separator: "、")
            let suffix = items.count > 4 ? "等" : ""
            let operation = inverse == .trash ? "副本将移入废纸篓。" : "文件将移回原位置。"
            return "\(verb)\(names)\(suffix)共 \(items.count) 项。\(operation)已变化的项目会跳过。"
        }
        var result = items.map { item in
            if inverse == .trash { return "将副本「\(item.output.jobPath)」移入废纸篓。" }
            if inverse == .restore { return "从废纸篓恢复副本到「\(item.sourcePath ?? "")」。" }
            return "将「\(item.output.jobPath)」移到「\(item.sourcePath ?? "")」。"
        }.joined(separator: "\n")
        if record.job.items.count > 1 {
            result += "\n仅\(verb)所选 \(items.count) 项。执行时已变化的项目会跳过。"
        }
        return result
    }

    static func make(_ record: FolioHistoryRecord, items: [FolioJobItemResult],
                     checks: [FolioUndoAvailability]) -> Self? {
        guard let first = items.first, first.index < checks.count else { return nil }
        let kind = checks[Int(first.index)].inverse
        guard items.allSatisfy({ item in
            guard item.index < checks.count, item.state == .completed, item.hasSource else { return false }
            let check = checks[Int(item.index)]
            return check.reason == .available && check.inverse == kind
                && (kind == .restore ? item.hasRecoveryLocation : item.hasOutput)
        }) else { return nil }
        switch (record.job.summary.kind, kind) {
        case (.copy, .trash), (.move, .move), (.moveToNewDirectory, .move), (.rename, .rename),
             (.restore, .trash), (.trash, .restore):
            return Self(record: record, items: items, inverse: kind)
        default: return nil
        }
    }

    @MainActor
    static func check(_ record: FolioHistoryRecord, using actions: FileOperations) async throws -> Self {
        let checks = try await actions.historyChecks(record)
        guard let choice = make(record, items: record.job.items, checks: checks) else {
            throw ActionFailure.rejected(checks.first(where: { $0.reason != .available })?.reason.explanation
                                          ?? "无法核实撤销条件。")
        }
        return choice
    }
}

extension FolioUndoAvailability.Reason {
    var explanation: String {
        switch self {
        case .unsupported: "此项不支持撤销。"
        case .incomplete: "缺少还原所需的位置或版本信息。"
        case .changed: "文件、位置或权限已变化，请重新检查。"
        case .occupied: "原位置已被占用，无法还原。"
        case .unverifiedTree: "无法核实文件夹中的全部项目。"
        case .renamedMove: "移动时名称已更改，无法还原原名。"
        case .trashUnavailable: "没有可恢复的废纸篓，无法撤销复制。"
        case .alreadyReversed: "已处理，请查看后续记录。"
        default: "无法核实撤销条件。"
        }
    }
}

struct SafetyChoice {
    let summary: FolioJobSummary
    let index: UInt64
    let check: FolioSafetyRestore

    var explanation: String {
        let path = String(decoding: check.path, as: UTF8.self)
        let expiry = Date(timeIntervalSince1970: Double(check.expiresUnixMillis) / 1000)
        return "将旧内容写回「\(path)」。如有当前版本，其内容将被替换。其他位置的文件保持原状。\n副本到期时间为 \(expiry.formatted())。"
    }
}

@MainActor @Observable
final class OperationHistory: Identifiable {
    let localFiles: LocalDirectorySource
    let selected: FolioResource?
    let directory: FolioLocation?
    private(set) var records: [FolioHistoryRecord] = []
    private(set) var busy = false
    private(set) var failure: String?
    private(set) var status: String?
    private(set) var unresolved: ActionRequestID?
    private(set) var revision = 0
    private var requestedUndo: UndoChoice?
    var confirmation: UndoChoice?
    var safetyConfirmation: SafetyChoice?

    init(localFiles: LocalDirectorySource, selected: FolioResource?, directory: FolioLocation? = nil,
         undo: UndoChoice? = nil) {
        self.localFiles = localFiles
        self.selected = selected
        self.directory = directory
        self.requestedUndo = undo
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        failure = nil
        status = nil
        let requested = requestedUndo
        requestedUndo = nil
        do {
            records = try await localFiles.actions.history()
            revision += 1
            // Never silently retarget a menu action to a newer record.
            if let requested {
                guard let latest = records.first, latest == requested.record else {
                    throw ActionFailure.rejected("最近的操作已变化，请重新选择。")
                }
                confirmation = try await UndoChoice.check(latest, using: localFiles.actions)
            }
        } catch {
            confirmation = nil
            failure = error.localizedDescription
        }
    }

    func confirm(_ choice: UndoChoice? = nil) async {
        guard !busy, choice != nil || unresolved != nil else { return }
        confirmation = nil
        busy = true
        failure = nil
        status = nil
        defer { busy = false; revision += 1 }
        let actions = localFiles.actions
        do {
            if let unresolved {
                let submission = try await actions.recover(unresolved)
                self.unresolved = nil
                let job = try await actions.watch(submission.summary)
                status = (job.summary.historyStep.redo ? "重做" : "撤销") + " · " + job.stateDescription
            } else if let choice {
                var completed = 0
                for item in choice.items {
                    status = "正在\(choice.verb)…"
                    do {
                        let submission = try await actions.reverse(choice.record.job.summary,
                                                                   index: item.index, inverse: choice.inverse)
                        unresolved = ActionRequestID(submission.summary)
                        let job = try await actions.watch(submission.summary)
                        unresolved = nil
                        if job.summary.state == .succeeded { completed += 1 }
                        status = "\(choice.verb) · \(job.stateDescription)"
                    } catch {
                        failure = "\(item.displayTitle) · \(error.localizedDescription)"
                        status = nil
                        if unresolved != nil { break }
                    }
                }
                if choice.items.count > 1 {
                    status = "\(choice.verb) · 已完成 \(completed)/\(choice.items.count)"
                }
            }
            records = try await actions.history()
        } catch {
            failure = error.localizedDescription
        }
    }

    func checkSafety(_ record: FolioHistoryRecord, item: FolioJobItemResult) async {
        guard !busy, unresolved == nil else { return }
        busy = true
        failure = nil
        status = nil
        defer { busy = false }
        do {
            let check = try await localFiles.actions.checkSafety(record.job.summary, index: item.index)
            safetyConfirmation = SafetyChoice(summary: record.job.summary, index: item.index, check: check)
        } catch { failure = error.localizedDescription }
    }

    func restore(_ choice: SafetyChoice) async {
        guard !busy else { return }
        safetyConfirmation = nil
        busy = true
        failure = nil
        defer { busy = false; revision += 1 }
        do {
            try await localFiles.actions.restoreSafety(choice.summary, index: choice.index)
            status = "旧内容已恢复"
        } catch { failure = error.localizedDescription }
    }
}
