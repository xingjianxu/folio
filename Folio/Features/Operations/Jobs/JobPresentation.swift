import Foundation

extension FolioJobSnapshot {
    var operationName: String { summary.kind.operationName }

    var isVerifying: Bool { summary.state == .running && summary.verification != nil }

    var stateDescription: String {
        switch summary.state {
        case .queued: "排队中"
        case .paused: "已暂停"
        case .running: isVerifying ? "校验中" : "进行中"
        case .waiting: recoveryPending ? "等待重连" : "等待决定"
        case .succeeded: "已完成"
        case .partial: summary.selectedCount == 0 && items.allSatisfy { $0.state == .skipped } ? "已跳过" : "部分完成"
        case .failed: "失败"
        case .cancelled: "已取消"
        case .interrupted: "已中断"
        default: "状态未知"
        }
    }

    var needsAttention: Bool {
        hasFailure || summary.state == .failed || summary.state == .interrupted
            || items.contains(where: \.didFail)
    }

    var hasPermissionWarning: Bool { items.contains(where: \.permissionsNotPreserved) }

    var itemCounts: String {
        if summary.selectedCount > 1 {
            return "共 \(summary.selectedCount) 项" + (items.count(where: \.didFail) == 32 ? " · 最多显示 32 个失败项" : "")
        }
        var counts: [String: Int] = [:]
        let order = ["已完成", "已跳过", "等待决定", "失败", "校验中", "已暂停", "进行中", "未开始", "状态未知"]
        for item in items {
            let label: String
            if item.state == .running {
                if summary.state == .paused {
                    label = "已暂停"
                } else if item.verifying == true {
                    label = "校验中"
                } else {
                    label = item.state.statusText
                }
            } else {
                label = item.state.statusText
            }
            counts[label, default: 0] += 1
        }
        return order.compactMap { label in
            counts[label].map { "\(label) \($0)" }
        }.joined(separator: " · ")
    }

    var byteProgress: String? {
        if (summary.state == .running || summary.state == .paused), let verification = summary.verification {
            if verification.bytesTotal > 0 {
                return "已校验 \(verification.bytesDone.jobSize) / \(verification.bytesTotal.jobSize)"
            }
            return "正在校验"
        }
        let done = summary.bytesDone.jobSize
        if summary.hasBytesTotal, summary.bytesTotal > 0 {
            return "\(done) / \(summary.bytesTotal.jobSize)"
        }
        return summary.bytesDone > 0 ? "已传输 \(done)" : nil
    }
}

extension FolioItemState {
    var statusText: String {
        switch self {
        case .pending: "未开始"
        case .running: "进行中"
        case .waiting: "等待决定"
        case .completed: "已完成"
        case .skipped: "已跳过"
        case .failed: "失败"
        default: "状态未知"
        }
    }
}

extension FolioJobItemResult {
    var didFail: Bool { hasFailure || state == .failed }

    var displayStatusText: String {
        state == .running && verifying == true ? "校验中" : state.statusText
    }

    var sourcePath: String? {
        hasSource ? source.address.jobPath : nil
    }

    /// Show only recorded outputs. A failed move may have both a source
    /// and a published copy, or its source may have changed externally.
    var moveReport: String {
        var lines = [state.statusText + " · " + displayTitle]
        if state != .completed, let sourcePath { lines.append("来源  " + sourcePath) }
        if hasOutput { lines.append("结果  " + output.jobPath) }
        if hasFailure { lines.append(failure) }
        return lines.joined(separator: "\n")
    }

    var displayTitle: String {
        if let sourcePath { return (sourcePath as NSString).lastPathComponent }
        if hasOutput { return output.displayName }
        if hasConflict { return conflict.existing.displayName }
        return "项目 \(index + 1)"
    }
}

extension FolioAddress {
    var jobPath: String {
        if case let .archiveMember(member) = value {
            return String(decoding: member.member, as: UTF8.self)
        }
        return String(decoding: local.path, as: UTF8.self)
    }
}

extension FolioResource {
    var jobPath: String { address.jobPath }

    var jobAttributes: String {
        var details: [String] = []
        if hasSizeBytes { details.append(sizeBytes.jobSize) }
        if hasModifiedUnixMillis {
            let time = Date(timeIntervalSince1970: Double(modifiedUnixMillis) / 1000)
            details.append(time.formatted(date: .abbreviated, time: .shortened))
        }
        return details.joined(separator: " · ")
    }
}
