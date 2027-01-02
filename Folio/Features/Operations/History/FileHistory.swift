import Foundation

extension ScheduledFileJob {
    mutating func purgeExpiredBackups(in directory: URL) -> Bool {
        HistoryVerifier.purgeExpiredBackups(in: directory, job: &self)
    }
}

extension FileScheduler {
    func history(latestOnly: Bool) -> [FolioHistoryRecord] {
        let finished = order.reversed().compactMap { jobs[$0]?.record }.filter(\.hasFinishedUnixMillis)
            .sorted { $0.finishedUnixMillis > $1.finishedUnixMillis }
        return latestOnly ? Array(finished.prefix(1)) : finished
    }

    func historyVersion(_ url: URL) throws -> String {
        try HistoryVerifier.historyVersion(url)
    }

    func historyChecks(_ summary: FolioJobSummary) async throws -> [FolioUndoAvailability] {
        guard let job = jobs[summary.jobID], job.record.job.summary == summary, !job.active else {
            throw ActionFailure.rejected("操作历史已变化，请刷新。")
        }
        let reversed = Set(jobs.values.compactMap { next -> UInt64? in
            let item = next.record.job.summary.historyStep
            return item.jobID == job.id && ![.failed, .cancelled].contains(next.state) ? item.index : nil
        })
        let verifier = historyVerifier
        return try await BlockingIO.run(queue: .transfer) {
            try verifier.checkUndoAvailability(job: job, reversed: reversed)
        }
    }

    func reverse(_ summary: FolioJobSummary, index: UInt64, inverse: FolioActionKind) async throws -> FolioJobSnapshot {
        let checks = try await historyChecks(summary)
        guard index < checks.count, let job = jobs[summary.jobID] else { throw ActionFailure.invalidResponse }
        let check = checks[Int(index)]
        guard check.reason == .available, check.inverse == inverse else {
            throw ActionFailure.rejected(check.reason.explanation)
        }
        let item = job.record.job.items[Int(index)]
        let currentSource = source
        let destination: FolioLocation? = try await BlockingIO.run(queue: .transfer) {
            let original = try LocalFiles.url(item.source.address)
            guard inverse == .move else { return nil }
            let folder = try LocalFiles.resource(at: original.deletingLastPathComponent(), source: currentSource)
            var loc = FolioLocation()
            loc.source = currentSource
            loc.address = folder.address
            return loc
        }
        let originalName = try await BlockingIO.run(queue: .transfer) {
            try LocalFiles.url(item.source.address).lastPathComponent
        }
        var action = FileActionPlan()
        action.instanceID = source.instanceID
        action.requestID = UUID().uuidString
        action.kind = inverse
        action.sources = [item.output.archiveSource]
        if let destination {
            action.destination = destination
        }
        if inverse == .rename { action.name = originalName }
        let step = FolioHistoryStep(jobID: summary.jobID, index: index, redo: summary.hasHistoryStep && !summary.historyStep.redo)
        return try await enqueue(action, reversing: step)
    }

    private func retention(for url: URL) -> (String, UInt64)? {
        preferences.policies.filter { key, _ in
            key == "/" || url.path == key || url.path.hasPrefix(key + "/")
        }.max { $0.key.count < $1.key.count }
    }

    func policy(_ folder: FolioLocation, days: UInt32?) throws -> FolioDirectoryHistory {
        guard folder.source == source, folder.address.local.kind == .directory else { throw DirectoryFailure(.unsupported) }
        let url = try LocalFiles.url(folder.address)
        if let days {
            preferences.policies[url.path] = days == 0 ? nil : UInt64(days) * 86_400_000
            try journal.save(preferences)
        }
        var result = FolioDirectoryHistory()
        result.path = folder.address.local.path
        if let (root, duration) = retention(for: url) {
            result.retentionMillis = duration
            if root != url.path { result.inheritedFrom = Data(root.utf8) }
        }
        return result
    }

    func captureSafety(_ job: inout Job, _ index: Int) async throws {
        let kind = job.kind
        let itemSource = job.record.job.items[index].source
        let choice = job.choices[index]
        let target = job.targets[index]
        let policies = preferences.policies
        let currentSource = source
        let verifier = historyVerifier
        let backup = try await BlockingIO.run(queue: .transfer) { () -> SavedVersion? in
            let url: URL
            switch kind {
            case .trash, .permanentDelete, .saveEdit:
                url = try LocalFiles.resolve(itemSource)
            default:
                let editing = [.addToArchive, .renameArchiveMember, .removeFromArchive].contains(kind)
                guard editing || choice == .replace, let target else { return nil }
                url = target
            }
            let network = try NetworkVolumes.check(url, writing: true)
            let protectReplacement = network != nil && ![.trash, .permanentDelete].contains(kind)
            let defaultBackup: UInt64? = protectReplacement ? 7 * 86_400_000 : nil
            let configured = policies.filter { key, _ in
                key == "/" || url.path == key || url.path.hasPrefix(key + "/")
            }.max { $0.key.count < $1.key.count }?.value
            guard let duration = configured ?? defaultBackup,
                  try LocalFiles.resource(at: url, source: currentSource).address.local.kind == .file else {
                return nil
            }
            return try verifier.makeBackup(of: url, duration: duration)
        }
        guard let backup else { return }
        guard jobs[job.id]?.state == .running else {
            let contents = backup.contents
            await BlockingIO.runNoThrow(queue: .transfer) { _ = unlink(contents.path) }
            return
        }
        job.safety[index] = backup
    }

    func safety(_ summary: FolioJobSummary, index: UInt64, restore: Bool) async throws -> FolioSafetyRestore {
        guard let job = jobs[summary.jobID], job.record.job.summary == summary,
              index < job.record.job.items.count, job.record.job.items[Int(index)].state == .completed,
              let copy = job.safety[Int(index)] else {
            throw ActionFailure.rejected("没有可用的旧内容，或文件已更改。")
        }
        let verifier = historyVerifier
        let valid = try await BlockingIO.run(queue: .transfer) {
            try verifier.verifyBackup(copy)
        }
        guard valid else {
            throw ActionFailure.rejected("没有可用的旧内容，或文件已更改。")
        }
        if restore {
            var protection: SavedVersion?
            let isRemote = try await BlockingIO.run(queue: .transfer) {
                try NetworkVolumes.check(copy.file, writing: true) != nil
            }
            if isRemote {
                try await NetworkFileSafety.confirm(copy.file)
                protection = try await BlockingIO.run(queue: .transfer) {
                    guard try LocalFiles.version(at: copy.file) == copy.version else { throw FileTransfer.changed }
                    return try verifier.makeBackup(of: copy.file, duration: 7 * 86_400_000)
                }
            }
            let staged = try await BlockingIO.run(queue: .transfer) {
                try verifier.stageBackupCopy(copy)
            }
            var stage = staged.stage
            do {
                try await NetworkFileSafety.$replacement.withValue(protection) {
                    try await FileTransfer.publishAsync(staged.temporary, to: copy.file, replacing: copy.version)
                }
                stage.disarm()
                if let protection {
                    await BlockingIO.runNoThrow(queue: .transfer) {
                        if (try? LocalFiles.version(at: protection.contents)) == protection.backupVersion {
                            try? FileManager.default.removeItem(at: protection.contents)
                        }
                    }
                }
            } catch {
                let cleanup = stage
                await BlockingIO.runNoThrow(queue: .transfer) { cleanup.cleanUp() }
                if let protection {
                    throw ActionFailure.rejected("\(error.localizedDescription) 本机备份位于 \(protection.contents.path)")
                }
                throw error
            }
        }
        return FolioSafetyRestore(path: LocalFiles.path(of: copy.file), expiresUnixMillis: copy.expires)
    }

    func knownTrashOriginURLs() -> [FolioActionSource: URL] {
        var result: [FolioActionSource: URL] = [:]
        for id in order.reversed() {
            guard let job = jobs[id], job.kind == .trash else { continue }
            for item in job.record.job.items where item.state == .completed && item.hasOutput {
                if result[item.output.archiveSource] == nil, let url = try? LocalFiles.url(item.source.address) {
                    result[item.output.archiveSource] = url
                }
            }
        }
        return result
    }

    func trash() async throws -> TrashListing {
        var known: [FolioActionSource: (FolioAddress, Int64)] = [:]
        for id in order {
            guard let job = jobs[id], job.kind == .trash else { continue }
            for item in job.record.job.items where item.hasOutput {
                known[item.output.archiveSource] = (item.source.address, job.record.finishedUnixMillis)
            }
        }
        let store = trashStore
        let knownOrigins = known
        return try await BlockingIO.run(queue: .transfer) {
            try store.list(knownOrigins: knownOrigins)
        }
    }
}
