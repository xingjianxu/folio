import Darwin
import Foundation

extension FileScheduler {
    func reportProgress(_ id: String, index: Int, bytesDone: UInt64) {
        guard var job = jobs[id], job.active,
              job.record.job.items.indices.contains(index),
              job.record.job.items[index].state == .running,
              job.record.job.items[index].verifying != true else { return }
        let previous = job.record.job.items[index].bytesDone
        guard bytesDone > previous else { return }
        job.record.job.summary.bytesDone += bytesDone - previous
        job.record.job.items[index].bytesDone = bytesDone
        try? commit(&job, checkpoint: false)
    }

    func beginVerification(_ id: String, index: Int, totalBytes: UInt64) {
        guard var job = jobs[id], job.active,
              job.record.job.items.indices.contains(index),
              job.record.job.items[index].state == .running else { return }
        let item = job.record.job.items[index]
        if item.hasBytesTotal && item.bytesDone < item.bytesTotal {
            job.record.job.summary.bytesDone += item.bytesTotal - item.bytesDone
            job.record.job.items[index].bytesDone = item.bytesTotal
        }
        job.record.job.items[index].verifying = true
        job.record.job.summary.verification = VerifyProgress(bytesDone: 0, bytesTotal: totalBytes)
        try? commit(&job, checkpoint: false)
    }

    func reportVerificationProgress(_ id: String, index: Int, bytesDone: UInt64) {
        guard var job = jobs[id], job.active,
              job.record.job.items.indices.contains(index),
              job.record.job.items[index].state == .running,
              job.record.job.items[index].verifying == true,
              var progress = job.record.job.summary.verification else { return }
        let clamped = min(bytesDone, progress.bytesTotal)
        guard clamped > progress.bytesDone else { return }
        progress.bytesDone = clamped
        job.record.job.summary.verification = progress
        try? commit(&job, checkpoint: false)
    }

    func endVerification(_ id: String, index: Int) {
        guard var job = jobs[id],
              job.record.job.items.indices.contains(index) else { return }
        let changed = job.record.job.items[index].verifying != nil || job.record.job.summary.verification != nil
        guard changed else { return }
        job.record.job.items[index].verifying = nil
        job.record.job.summary.verification = nil
        try? commit(&job, checkpoint: false)
    }

    func run(_ id: String) async {
        defer {
            workers[id] = nil
            if jobs[id]?.active != true { throttle.unregister(jobID: id) }
            if let start = started.removeValue(forKey: id) {
                jobs[id]?.queueEntry.activeMicros += (DispatchTime.now().uptimeNanoseconds - start) / 1000
            }
            let busy = !live.isEmpty || !workers.isEmpty
            active.withLock { $0 = busy }
            schedule()
        }
        guard var job = jobs[id], job.state == .queued else { return }
        do {
            job.transition(.running)
            try commit(&job)
            if job.timing == .preScan {
                for index in job.record.job.items.indices where job.record.job.items[index].state == .pending {
                    _ = try collision(&job, index)
                }
                if !job.record.job.conflicts.isEmpty {
                    job.transition(.waiting)
                    try commit(&job)
                    return
                }
            }
            var index = 0
            while index < job.record.job.items.count {
                defer { index += 1 }
                _ = try await allowance(id, maximum: 0)
                guard let latest = jobs[id], latest.state == .running else { return }
                job = latest
                guard job.recoveryIndex == nil || job.recoveryIndex == index else { continue }
                guard job.record.job.items[index].state == .pending else { continue }
                do {
                    try verify(job, at: index)
                    if try collision(&job, index) {
                        if job.timing == .pauseOnConflict { job.transition(.waiting) }
                        try commit(&job)
                        if job.state == .waiting { return }
                        continue
                    }
                    if job.record.job.items[index].state == .skipped { try commit(&job); continue }
                    job.record.job.items[index].state = .running
                    let replacing = job.choices[index] == .replace ||
                        [.saveEdit, .addToArchive, .renameArchiveMember, .removeFromArchive].contains(job.kind)
                    if replacing, let target = job.targets[index], try NetworkVolumes.check(target, writing: true) != nil {
                        try await NetworkFileSafety.confirm(target)
                        try Task.checkCancellation()
                        guard jobs[id]?.state == .running else { return }
                        try verify(job, at: index)
                    }
                    try captureSafety(&job, index)
                    try commit(&job)
                    let result = try await NetworkFileSafety.$replacement.withValue(job.safety[index]) {
                        try await perform(job, index: index)
                    }
                    if let output = result.url, !job.action.relativePaths.isEmpty || job.kind == .createDirectory ||
                        job.kind == .moveToNewDirectory || job.kind == .createSymlink {
                        try NetworkVolumes.check(output, writing: true)?.ftp?.verify(output)
                    }
                    guard let current = jobs[id] else { return }
                    job = current
                    let input = job.record.job.items[index].source
                    if let url = result.url {
                        let output = try LocalFiles.resource(at: url, source: source)
                        job.record.job.items[index].output = output
                        if job.action.archiveOptions.quickZIP == true {
                            job.targets[index] = url
                            job.record.targets[UInt64(index)] = output.address.local.path
                            job.record.job.items[index].archiveNamesAdjusted = result.adjustedNames
                        }
                        if job.kind == .trash {
                            job.record.job.items[index].recoveryLocation = .with {
                                $0.source = source
                                $0.address = output.address
                            }
                        }
                        job.outputVersions[index] = try historyVersion(url)
                        if job.safety[index]?.file == url {
                            job.safety[index]?.version = try LocalFiles.version(at: url)
                        }
                    }
                    job.record.job.items[index].permissionsNotPreserved = !result.preserved
                    job.record.job.items[index].verifying = nil
                    job.record.job.summary.verification = nil
                    let item = job.record.job.items[index]
                    if item.hasBytesTotal {
                        job.record.job.summary.bytesDone += item.bytesTotal - min(item.bytesDone, item.bytesTotal)
                        job.record.job.items[index].bytesDone = item.bytesTotal
                    }
                    if let error = result.failure { throw ActionFailure.rejected(error) }
                    job.record.job.items[index].state = .completed
                    try commit(&job)
                    if item.hasSource && item.hasOutput && input.address.archiveMember.member.isEmpty
                        && job.choices[index] != .mergeDirectories {
                        do {
                            try await information.didPerform(job.kind, source: input, output: item.output)
                        } catch {
                            guard let latest = jobs[id] else { return }
                            job = latest
                            job.record.job.items[index].failure = "文件操作已完成，但元数据更新失败。\(error.localizedDescription)"
                            try commit(&job)
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    if let current = jobs[id], current.record.job.items[index].state == .running {
                        if !job.record.job.items[index].hasOutput { job = current }
                    }
                    guard job.active else { return }
                    job.record.job.items[index].verifying = nil
                    job.record.job.summary.verification = nil
                    job.record.job.items[index].state = .failed
                    if job.kind == .copy { job.record.job.items[index].copyFailedAt = .now }
                    var message = error.localizedDescription
                    if let copy = job.safety[index], NetworkVolumes.known(copy.file) != nil {
                        message += " 本机备份位于 \(copy.contents.path)"
                    }
                    job.record.job.items[index].failure = message
                    try commit(&job)
                }
                await Task.yield()
            }
            guard var latest = jobs[id], latest.active, latest.state != .paused else { return }
            if latest.kind == .move && latest.recoveryIndex == nil && latest.record.job.conflicts.isEmpty {
                finishDirectoryMoves(&latest)
            }
            finish(&latest)
            try commit(&latest)
        } catch {
            guard var latest = jobs[id], latest.active else { return }
            latest.transition(.interrupted)
            if !(error is CancellationError) { latest.record.job.failure = error.localizedDescription }
            do { try commit(&latest) }
            catch {
                latest.record.job.failure = "无法保存任务状态。\(error.localizedDescription)"
                jobs[id] = latest
                publish(latest)
            }
        }
    }

    func finish(_ job: inout Job) {
        let rows = job.record.job.items
        if job.recoveryIndex != nil && rows.contains(where: { [.pending, .running, .waiting].contains($0.state) }) {
            job.recoveryIndex = nil
            job.transition(.interrupted)
        } else if rows.contains(where: \.hasConflict) {
            job.transition(.waiting)
        } else if rows.allSatisfy({ $0.state == .completed && !$0.hasFailure }) {
            job.transition(.succeeded)
        } else if rows.contains(where: \.didFail) && !rows.contains(where: { $0.state == .completed }) {
            job.transition(.failed)
        } else {
            job.transition(.partial)
        }
    }

    struct Output {
        let url: URL?
        var preserved = true
        var failure: String?
        var adjustedNames = false
    }

    private func perform(_ job: Job, index: Int) async throws -> Output {
        let item = job.record.job.items[index]
        let kind = job.kind
        let input = item.source
        let target = job.targets[index]
        let files = FileManager.default
        let stale = FileTransfer.changed
        switch kind {
        case .createDirectory, .createFile, .moveToNewDirectory:
            if kind == .moveToNewDirectory && index != 0 { break }
            guard let target else { throw ActionFailure.rejected("相对路径无效。") }
            if !job.action.relativePaths.isEmpty {
                try FileTransfer.create(job.action.relativePaths[index], under: LocalFiles.url(job.action.destination.address),
                                        folder: kind == .createDirectory)
            } else if kind == .createFile {
                try FileTransfer.write(edits[job.id] ?? Data(), to: target)
            } else {
                try files.createDirectory(at: target, withIntermediateDirectories: false)
            }
            return Output(url: target)
        case .saveEdit:
            guard let target, let data = edits[job.id], let original = job.versions[index] else { throw stale }
            let preserved = try FileTransfer.write(data, to: target, replacing: original)
            return Output(url: target, preserved: preserved)
        case .trash:
            return Output(url: try moveToTrash(LocalFiles.resolve(input)))
        case .permanentDelete:
            let url = try LocalFiles.resolve(input)
            try removeReviewed(url, review: reviews[job.id])
            try NetworkVolumes.check(url)?.ftp?.verify(url, removed: true)
            return Output(url: nil)
        case .createArchive, .addToArchive, .renameArchiveMember, .removeFromArchive:
            let output = try await archives.perform(job.action, index: index, target: target, password: passwords[job.id] ?? "")
            return Output(url: output.url, adjustedNames: output.adjustedNames)
        default: break
        }
        guard let target else { throw stale }
        if case .archiveMember = input.address.value {
            try await archives.extract(input, to: target, password: passwords[job.id] ?? "")
            return Output(url: target)
        }
        let url = try LocalFiles.resolve(input)
        if kind == .createSymlink {
            try files.createSymbolicLink(at: target, withDestinationURL: url)
            return Output(url: target)
        }
        if job.choices[index] == .mergeDirectories {
            try merge(job, index: index, from: url, into: target)
            return Output(url: target)
        }
        let moving = [.move, .moveToNewDirectory, .rename, .restore].contains(kind) && job.recoveryIndex == nil
        let replacing = job.choices[index] == .replace ? job.existing[index] : nil
        if try moving && (LocalFiles.metadata(url).st_dev == LocalFiles.metadata(target.deletingLastPathComponent()).st_dev) {
            try FileTransfer.publish(url, to: target, replacing: replacing)
            return Output(url: target)
        }
        // Cross-volume deletion is authorized only for the original tree.
        // The last check uses unlink/rmdir on known entries, never a recursive remove.
        let removal = moving ? try capture([input], emptyTrash: false) : nil
        let targetCaps = VolumeCapabilities.of(target.deletingLastPathComponent())
        let verifyContent = job.action.verifyContent == true
        var preserved = true
        let inputKind = input.address.local.kind
        if inputKind == .file || inputKind == .directory {
            let jobID = job.id
            let onVerifyStart: (@Sendable (UInt64) async -> Void)? = verifyContent ? { @Sendable totalBytes in
                await self.beginVerification(jobID, index: index, totalBytes: totalBytes)
            } : nil
            let onVerifyProgress: (@Sendable (UInt64) -> Void)? = verifyContent ? { @Sendable bytes in
                _ = Task { await self.reportVerificationProgress(jobID, index: index, bytesDone: bytes) }
            } : nil
            let copyResult: FileTransfer.CopyResult
            do {
                copyResult = try await FileTransfer.copy(
                    url,
                    to: target,
                    job: job,
                    index: index,
                    throttle: throttle,
                    verify: verifyContent,
                    expectedSourceVersion: job.versions[index],
                    onProgress: { bytes in
                        Task { await self.reportProgress(jobID, index: index, bytesDone: bytes) }
                    },
                    onVerifyStart: onVerifyStart,
                    onVerifyProgress: onVerifyProgress
                )
            } catch {
                if verifyContent { endVerification(jobID, index: index) }
                throw error
            }
            if verifyContent { endVerification(jobID, index: index) }
            preserved = copyResult.preserved
        } else if inputKind == .symlink {
            guard replacing == nil else { throw stale }
            let staged = FileTransfer.staging(at: target)
            let linkDestination = try files.destinationOfSymbolicLink(atPath: url.path)
            try files.createSymbolicLink(atPath: staged.path, withDestinationPath: linkDestination)
            var stage = try FileTransfer.StagingEntry(staged)
            defer { stage.cleanUp() }
            if verifyContent {
                beginVerification(job.id, index: index, totalBytes: 0)
                defer { endVerification(job.id, index: index) }
                guard try files.destinationOfSymbolicLink(atPath: staged.path) == linkDestination else {
                    throw FileTransfer.verificationFailed
                }
            }
            try verify(job, at: index)
            try FileTransfer.publish(staged, to: target)
            stage.disarm()
        } else {
            throw DirectoryFailure(.unsupported)
        }
        if moving {
            do {
                try verify(job, at: index)
                if targetCaps.supportsPermissions && !preserved {
                    throw ActionFailure.rejected("副本权限不一致，已保留源文件。")
                }
                try Self.verifyTransferStructure(url, target)
                try NetworkVolumes.check(target)?.ftp?.verify(target)
                try Task.checkCancellation()
                try removeReviewed(url, review: removal)
                try NetworkVolumes.check(url)?.ftp?.verify(url, removed: true)
            } catch {
                return Output(url: target, preserved: preserved, failure: "已保留副本。\(error.localizedDescription)")
            }
        }
        return Output(url: target, preserved: preserved)
    }

    /// Lightweight structural check before removing the source of a cross-volume move:
    /// verifies entry kinds, directory child sets, regular file byte sizes, and symlink
    /// targets without re-reading file contents for full SHA-256 digests.
    static func verifyTransferStructure(_ from: URL, _ to: URL) throws {
        try Task.checkCancellation()
        let lhs = try LocalFiles.metadata(from)
        let rhs = try LocalFiles.metadata(to)
        guard lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT else { throw FileTransfer.changed }
        let files = FileManager.default
        switch lhs.st_mode & S_IFMT {
        case S_IFDIR:
            let names = try LocalFiles.names(in: from)
            guard try Set(names) == Set(LocalFiles.names(in: to)) else { throw FileTransfer.changed }
            for name in names {
                try verifyTransferStructure(from.appending(path: name), to.appending(path: name))
            }
        case S_IFREG:
            guard lhs.st_size == rhs.st_size else { throw FileTransfer.changed }
        case S_IFLNK:
            guard try files.destinationOfSymbolicLink(atPath: from.path) ==
                files.destinationOfSymbolicLink(atPath: to.path) else { throw FileTransfer.changed }
        default:
            throw DirectoryFailure(.unsupported)
        }
    }

    /// A merged source can only be removed after all its children have
    /// finished. A skipped child or a concurrent addition leaves it intact.
    private func finishDirectoryMoves(_ job: inout Job) {
        for index in job.record.job.items.indices.reversed() where job.choices[index] == .mergeDirectories {
            let item = job.record.job.items[index]
            guard item.state == .completed else { continue }
            guard let url = try? LocalFiles.resolve(item.source), rmdir(url.path) == 0 else {
                job.record.job.items[index].failure = "源文件夹已变化或仍有未移动的项目，已保留。"
                continue
            }
        }
    }

    private func merge(_ job: Job, index: Int, from: URL, into: URL) throws {
        guard try LocalFiles.version(at: into) == job.existing[index], var updated = jobs[job.id] else {
            throw FileTransfer.changed
        }
        for file in try LocalFiles.children(of: from) {
            let child = try LocalFiles.resource(at: file, source: source)
            let i = updated.record.job.items.count
            let target = into.appending(path: file.lastPathComponent)
            updated.record.job.items.append(.with {
                $0.index = UInt64(i)
                $0.source = child.archiveSource
                $0.state = .pending
            })
            updated.sources[i] = child
            updated.versions[i] = try LocalFiles.version(at: file)
            updated.targets[i] = target
            updated.record.targets[UInt64(i)] = LocalFiles.path(of: target)
        }
        try commit(&updated)
    }
}
