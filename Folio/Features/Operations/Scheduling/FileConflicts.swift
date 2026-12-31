import Foundation

extension FileScheduler {
    private var staleDecision: ActionFailure { .rejected("冲突状态已变化，请刷新后重新确认。") }

    private func direction(_ job: Job, _ index: Int) -> String {
        let file = job.record.job.items[index].conflict.existing.address.local.kind
        let input = job.record.job.items[index].source.address.local.kind
        return "\(job.targets[index]?.deletingLastPathComponent().path ?? "")/\(input.rawValue):\(file.rawValue)"
    }

    private func available(_ job: Job, _ index: Int) -> [FolioConflictChoice] {
        let item = job.record.job.items[index]
        var choices: [FolioConflictChoice] = [.skip, .keepBoth, .rename]
        if item.hasSource, [.copy, .move, .restore].contains(job.kind) {
            if item.source.address.local.kind == .directory && item.conflict.existing.address.local.kind == .directory {
                choices.append(.mergeDirectories)
            } else if item.source.address.local.kind == .file && item.conflict.existing.address.local.kind == .file &&
                        item.source.id != item.conflict.existing.id {
                choices += [.replace, .replaceIfOlder, .replaceIfSmaller, .skipIfIdentical]
            }
        }
        return choices
    }

    private func pin(_ job: inout Job, _ index: Int, _ url: URL) throws {
        var conflict = FolioJobConflict()
        conflict.conflictID = UUID().uuidString
        conflict.existing = try LocalFiles.resource(at: url, source: source)
        job.existing[index] = try LocalFiles.version(at: url)
        job.record.job.items[index].conflict = conflict
        job.record.job.items[index].state = .waiting
    }

    /// Return true for a blocking decision. Missing targets are always
    /// published with RENAME_EXCL even when the preflight saw no conflict.
    func collision(_ job: inout Job, _ index: Int) throws -> Bool {
        // Quick ZIP chooses a free name atomically when the verified archive is published.
        if job.kind == .createArchive && job.action.archiveOptions.quickZIP == true { return false }
        guard let url = job.targets[index], (try? LocalFiles.metadata(url)) != nil,
              ![.saveEdit, .createSymlink, .addToArchive, .removeFromArchive, .renameArchiveMember].contains(job.kind),
              !(job.kind == .copy && job.action.hasName), job.action.relativePaths.isEmpty,
              job.kind != .moveToNewDirectory, job.kind != .rename else { return false }
        if job.choices[index] != nil, try LocalFiles.version(at: url) == job.existing[index] { return false }
        job.choices[index] = nil
        try pin(&job, index, url)
        let scope = direction(job, index)
        if let choice = job.replaceRemaining[scope], available(job, index).contains(choice),
           !protectsPublished(job, index: index, choice: choice) {
            try apply(choice, name: nil, to: &job, at: index)
        }
        return job.record.job.items[index].hasConflict
    }

    private func protectsPublished(_ job: Job, index: Int, choice: FolioConflictChoice) -> Bool {
        guard [.replace, .replaceIfOlder, .replaceIfSmaller].contains(choice) else { return false }
        let existing = job.record.job.items[index].conflict.existing
        return job.record.job.items.contains {
            $0.hasOutput && ($0.output.id == existing.id || $0.output.address == existing.address)
        }
    }

    private func conflict(_ query: FolioConflictQuery) throws -> (Job, Int) {
        guard let job = jobs[query.jobID], job.state == .waiting, source.instanceID == query.instanceID,
              job.record.job.summary.revision == query.revision,
              let index = job.record.job.items.firstIndex(where: {
                  $0.hasConflict && $0.conflict.conflictID == query.conflictID
              }) else { throw staleDecision }
        return (job, index)
    }

    func review(_ query: FolioConflictQuery) throws -> FolioConflictReview {
        let (job, index) = try conflict(query)
        var review = FolioConflictReview()
        review.query = query
        if let source = job.sources[index] { review.source = source }
        review.available = available(job, index)
        if let suggestion = preferences.suggestions[direction(job, index)], review.available.contains(suggestion) {
            review.suggestion = suggestion
        }
        return review
    }

    func decide(_ decision: FolioConflictDecision) throws -> FolioJobSnapshot {
        var (job, current) = try conflict(decision.query)
        let choice = decision.choice
        guard available(job, current).contains(choice),
              choice != .rename || (decision.scope == .item && Self.validLeaf(decision.name)) else {
            throw ActionFailure.rejected("请选择有效的冲突处理方式。")
        }
        let key = direction(job, current)
        var indices = [current]
        if decision.scope == .remaining {
            indices += job.record.job.items.indices.filter {
                $0 != current && job.record.job.items[$0].hasConflict && direction(job, $0) == key &&
                    available(job, $0).contains(choice) && !protectsPublished(job, index: $0, choice: choice)
            }
            job.replaceRemaining[key] = choice
        }
        for index in indices {
            guard let url = job.targets[index] else { throw staleDecision }
            if (try? LocalFiles.version(at: url)) != job.existing[index] {
                if (try? LocalFiles.metadata(url)) != nil {
                    try pin(&job, index, url)
                } else {
                    job.record.job.items[index].clearConflict()
                    job.record.job.items[index].state = .pending
                }
                continue
            }
            try apply(choice, name: decision.name, to: &job, at: index)
        }
        if decision.scope == .saveRule {
            preferences.suggestions[key] = choice
            try journal.save(preferences)
        }
        if job.record.job.conflicts.isEmpty || job.timing != .preScan && job.record.job.items.contains(where: { $0.state == .pending }) {
            job.transition(.queued)
        }
        try commit(&job)
        schedule()
        return job.snapshot
    }

    private func apply(_ choice: FolioConflictChoice, name: String?, to job: inout Job, at index: Int) throws {
        guard let url = job.targets[index] else { throw staleDecision }
        let existing = job.record.job.items[index].conflict.existing
        let original = job.sources[index]
        var next: FolioItemState = .pending
        switch choice {
        case .skip: next = .skipped
        case .rename, .keepBoth:
            let target = choice == .rename ? url.deletingLastPathComponent().appending(path: name ?? "") : Self.freeName(url, in: job)
            guard (try? LocalFiles.metadata(target)) == nil else { throw ActionFailure.rejected("新名称已被占用。") }
            job.targets[index] = target
            job.record.targets[UInt64(index)] = LocalFiles.path(of: target)
            job.existing[index] = nil
        case .skipIfIdentical:
            guard let original else { throw staleDecision }
            if try FileTransfer.digest(LocalFiles.url(original.address)) != FileTransfer.digest(url) { return }
            next = .skipped
        case .mergeDirectories: job.choices[index] = .mergeDirectories
        case .replace, .replaceIfSmaller, .replaceIfOlder:
            guard let original else { throw staleDecision }
            if choice == .replaceIfOlder && original.modifiedUnixMillis <= existing.modifiedUnixMillis ||
                choice == .replaceIfSmaller && original.sizeBytes <= existing.sizeBytes {
                next = .skipped
            } else {
                job.choices[index] = .replace
            }
        default: throw staleDecision
        }
        job.record.job.items[index].state = next
        job.record.job.items[index].clearConflict()
    }

    static func freeName(_ url: URL, in job: Job? = nil) -> URL {
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let parent = url.deletingLastPathComponent()
        var number = 2
        while true {
            let leaf = "\(base) \(number)" + (ext.isEmpty ? "" : "." + ext)
            let candidate = parent.appending(path: leaf)
            if (try? LocalFiles.metadata(candidate)) == nil, job?.targets.values.contains(candidate) != true {
                return candidate
            }
            number += 1
        }
    }
}
