import Foundation

extension FileScheduler {
    private var changedReview: ActionFailure { .rejected("任务或文件已变化，请重新核对。") }

    func recovery(_ summary: FolioJobSummary) throws -> FolioRecoveryReview {
        guard let job = jobs[summary.jobID], job.state == .interrupted, job.record.job.summary == summary else {
            throw changedReview
        }
        var review = FolioRecoveryReview()
        review.query.instanceID = source.instanceID
        review.query.jobID = summary.jobID
        review.query.revision = summary.revision
        for (index, item) in job.record.job.items.enumerated() where [.pending, .running, .waiting].contains(item.state) {
            var entry = FolioRecoveryEntry()
            entry.index = item.index
            if item.hasSource { entry.source = item.source.address }
            let target = job.targets[index]
            if let target {
                entry.target = LocalFiles.path(of: target)
                entry.targetVersion = (try? LocalFiles.version(at: target)) ?? ""
            }
            if item.hasConflict {
                entry.state = .conflict
            } else if job.choices[index] != nil || job.kind == .saveEdit {
                entry.state = .overwrite
            } else if job.kind == .trash || job.kind == .permanentDelete {
                entry.state = .delete
            } else if [.createArchive, .addToArchive, .removeFromArchive, .renameArchiveMember].contains(job.kind) ||
                        !item.source.address.archiveMember.member.isEmpty {
                entry.state = .redoArchive
            } else if let offset = job.offsets[index], let target, [.copy, .move].contains(job.kind) {
                if !entry.targetVersion.isEmpty {
                    entry.state = .uncertain
                } else if let input = try? LocalFiles.resolve(item.source),
                          (try? LocalFiles.metadata(target.deletingLastPathComponent())) != nil {
                    do {
                        try FileTransfer.verifyPrefix(offset, input: input, target: target)
                        entry.state = .canResume
                    } catch { entry.state = .uncertain }
                } else { entry.state = .waitingForSource }
            } else { entry.state = .uncertain }
            review.entries.append(entry)
        }
        return review
    }

    func decideRecovery(_ decision: FolioRecoveryDecision, summary: FolioJobSummary) throws -> FolioJobSnapshot {
        let review = try recovery(summary)
        guard let entry = review.entries.first(where: { $0 == decision.entry }),
              review.query == decision.query, var job = jobs[summary.jobID] else { throw changedReview }
        let index = Int(entry.index)
        switch decision.choice {
        case .resume:
            guard entry.state == .canResume else { throw changedReview }
            job.record.job.items[index].state = .pending
            job.recoveryIndex = index
            job.transition(.queued)
            job.queueEntry.priority = .immediate
        case .skip:
            if let offset = job.offsets.removeValue(forKey: index),
               (try? LocalFiles.resource(at: offset.temporary, source: source).id) == offset.temporaryID {
                try FileManager.default.removeItem(at: offset.temporary)
            }
            job.record.job.items[index].clearConflict()
            job.record.job.items[index].state = .skipped
            if review.entries.count == 1 { finish(&job) }
        default: throw changedReview
        }
        try commit(&job)
        schedule()
        return job.snapshot
    }
}
