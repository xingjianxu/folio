import Foundation

extension FileScheduler {
    private var changedReview: ActionFailure { .rejected("任务或文件已变化，请重新核对。") }

    func recovery(_ summary: FolioJobSummary) async throws -> FolioRecoveryReview {
        guard let job = jobs[summary.jobID], job.state == .interrupted, job.record.job.summary == summary else {
            throw changedReview
        }
        let currentSource = source
        return try await BlockingIO.run(queue: .transfer) {
            var review = FolioRecoveryReview()
            review.query.instanceID = currentSource.instanceID
            review.query.jobID = summary.jobID
            review.query.revision = summary.revision
            for (index, item) in job.record.job.items.enumerated() where [.pending, .running, .waiting].contains(item.state) {
                try BlockingIO.checkCancellation()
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
                } else if [.copy, .move].contains(job.kind), item.state == .running, let target {
                    if !entry.targetVersion.isEmpty {
                        entry.state = .uncertain
                    } else {
                        do {
                            let input = try LocalFiles.resolve(item.source)
                            _ = try NetworkVolumes.check(target, writing: true)
                            if let root = job.targetRoot { _ = try LocalFiles.resolve(root) }
                            let parentInfo = try LocalFiles.metadata(target.deletingLastPathComponent())
                            guard (parentInfo.st_mode & S_IFMT) == S_IFDIR else {
                                entry.state = .waitingForSource
                                review.entries.append(entry)
                                continue
                            }
                            if let expectedSource = job.versions[index],
                               (try? LocalFiles.version(at: input)) != expectedSource {
                                entry.state = .uncertain
                            } else {
                                entry.state = .canResume
                            }
                        } catch {
                            entry.state = .waitingForSource
                        }
                    }
                } else {
                    entry.state = .uncertain
                }
                review.entries.append(entry)
            }
            return review
        }
    }

    func decideRecovery(_ decision: FolioRecoveryDecision, summary: FolioJobSummary) async throws -> FolioJobSnapshot {
        let review = try await recovery(summary)
        guard let entry = review.entries.first(where: { $0 == decision.entry }),
              review.query == decision.query, var job = jobs[summary.jobID],
              job.state == .interrupted, job.record.job.summary == summary else { throw changedReview }
        let index = Int(entry.index)
        switch decision.choice {
        case .resume:
            guard entry.state == .canResume else { throw changedReview }
            let previousBytes = job.record.job.items[index].bytesDone
            job.record.job.summary.bytesDone -= min(job.record.job.summary.bytesDone, previousBytes)
            job.record.job.items[index].bytesDone = 0
            job.record.job.items[index].state = .pending
            job.recoveryIndex = index
            job.transition(.queued)
            job.queueEntry.priority = .immediate
        case .skip:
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
