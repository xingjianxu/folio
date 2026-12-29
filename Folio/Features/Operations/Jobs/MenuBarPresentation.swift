import Foundation

extension FolioActionKind {
    var operationName: String {
        switch self {
        case .saveEdit: "保存编辑"
        case .createFile: "新建文件"
        case .createDirectory: "新建文件夹"
        case .rename: "重命名"
        case .createArchive: "创建压缩包"
        case .addToArchive: "添加到压缩包"
        case .removeFromArchive: "从压缩包移除"
        case .renameArchiveMember: "重命名压缩包成员"
        case .createSymlink: "创建符号链接"
        case .copy: "复制"
        case .move: "移动"
        case .moveToNewDirectory: "移入新文件夹"
        case .restore: "还原"
        case .trash: "移入废纸篓"
        case .permanentDelete: "永久删除"
        default: "文件操作"
        }
    }
}

extension UInt64 {
    var jobSize: String {
        // Keep both sides of small transfers in bytes, including a zero checkpoint.
        self < 1_000 ? "\(self) B" : formatted(.byteCount(style: .file))
    }
}

extension FolioJobMessage {
    var title: String {
        let operation = job.kind.operationName
        switch category {
        case .conflict: return "\(operation)遇到冲突"
        case .exception: return "\(operation)出现异常"
        case .recovery: return "\(operation)需要恢复"
        case .completion: return operation + (job.state == .partial ? "已部分完成" : "已完成")
        default: return operation
        }
    }
}

/// Sample file transfer checkpoints against active time only. Skipping a
/// pause or an admission wait preserves the scale of the time axis.
struct JobRates: Equatable {
    private var last: FolioQueueEntry?
    private(set) var values: [Double] = []

    mutating func sample(_ row: FolioQueueEntry) {
        defer { last = row }
        guard let last, row.phase == .executing, last.phase == .executing,
              row.activeMicros > last.activeMicros, row.bytesDone >= last.bytesDone else { return }
        let elapsed = Double(row.activeMicros - last.activeMicros) / 1_000_000
        values.append(Double(row.bytesDone - last.bytesDone) / elapsed)
        if values.count > 45 { values.removeFirst() }
    }
}
