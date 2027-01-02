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
        job.record.job.summary.revision += 1
        jobs[id] = job
        publishProgress(job, updatedIndex: index)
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
        job.record.job.summary.revision += 1
        jobs[id] = job
        publish(job)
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
        job.record.job.summary.revision += 1
        jobs[id] = job
        publishProgress(job, updatedIndex: index)
    }

    func endVerification(_ id: String, index: Int) {
        guard var job = jobs[id],
              job.record.job.items.indices.contains(index) else { return }
        let changed = job.record.job.items[index].verifying != nil || job.record.job.summary.verification != nil
        guard changed else { return }
        job.record.job.items[index].verifying = nil
        job.record.job.summary.verification = nil
        job.record.job.summary.revision += 1
        jobs[id] = job
        publish(job)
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
                    _ = try await collision(&job, index)
                }
                guard let latest = jobs[id], latest.state == .running else { return }
                if !job.record.job.conflicts.isEmpty {
                    job.transition(.waiting)
                    try commit(&job)
                    return
                }
            }
            var index = 0
            while index < job.record.job.items.count {
                defer { index += 1 }
                try await throttle.waitUntilActive(jobID: id)
                guard let latest = jobs[id], latest.state == .running else { return }
                job = latest
                guard job.recoveryIndex == nil || job.recoveryIndex == index else { continue }
                guard job.record.job.items[index].state == .pending else { continue }
                do {
                    try await verify(job, at: index)
                    if try await collision(&job, index) {
                        guard jobs[id]?.state == .running else { return }
                        if job.timing == .pauseOnConflict {
                            job.transition(.waiting)
                            try commit(&job)
                            return
                        }
                        try commitItemDelta(&job, index: index, immediate: false)
                        continue
                    }
                    guard jobs[id]?.state == .running else { return }
                    if job.record.job.items[index].state == .skipped {
                        try commitItemDelta(&job, index: index, immediate: false)
                        continue
                    }
                    job.record.job.items[index].state = .running
                    let replacing = job.choices[index] == .replace ||
                        [.saveEdit, .addToArchive, .renameArchiveMember, .removeFromArchive].contains(job.kind)
                    if replacing, let target = job.targets[index] {
                        let isRemote = try await BlockingIO.run(queue: .transfer) {
                            try NetworkVolumes.check(target, writing: true) != nil
                        }
                        if isRemote {
                            try await NetworkFileSafety.confirm(target)
                            try Task.checkCancellation()
                            guard jobs[id]?.state == .running else { return }
                            try await verify(job, at: index)
                        }
                    }
                    try await captureSafety(&job, index)
                    guard jobs[id]?.state == .running else { return }
                    // Flush immediately when a safety backup was captured so recovery can locate it.
                    try commitItemDelta(&job, index: index, immediate: job.safety[index] != nil)
                    let result = try await NetworkFileSafety.$replacement.withValue(job.safety[index]) {
                        try await perform(job, index: index)
                    }
                    if let output = result.url, !job.action.relativePaths.isEmpty || job.kind == .createDirectory ||
                        job.kind == .moveToNewDirectory || job.kind == .createSymlink {
                        if let ftp = try await BlockingIO.run(queue: .transfer, { try NetworkVolumes.check(output, writing: true)?.ftp }) {
                            try await ftp.verify(output)
                        }
                    }
                    guard let current = jobs[id] else { return }
                    job = current
                    let input = job.record.job.items[index].source
                    if let url = result.url {
                        let currentSource = source
                        let needsSafetyVersion = job.safety[index]?.file == url
                        let metadata = try await BlockingIO.run(queue: .transfer) {
                            (
                                output: try LocalFiles.resource(at: url, source: currentSource),
                                historyVersion: try HistoryVerifier.historyVersion(url),
                                safetyVersion: needsSafetyVersion ? try LocalFiles.version(at: url) : nil
                            )
                        }
                        let output = metadata.output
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
                        job.outputVersions[index] = metadata.historyVersion
                        if let safetyVersion = metadata.safetyVersion {
                            job.safety[index]?.version = safetyVersion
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
                    try commitItemDelta(&job, index: index, immediate: false)
                    if item.hasSource && item.hasOutput && input.address.archiveMember.member.isEmpty
                        && job.choices[index] != .mergeDirectories {
                        do {
                            try await information.didPerform(job.kind, source: input, output: item.output)
                        } catch {
                            guard let latest = jobs[id] else { return }
                            job = latest
                            job.record.job.items[index].failure = "文件操作已完成，但元数据更新失败。\(error.localizedDescription)"
                            try commitItemDelta(&job, index: index, immediate: true)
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
                    try commitItemDelta(&job, index: index, immediate: true)
                }
                await Task.yield()
            }
            guard var latest = jobs[id], latest.active, latest.state != .paused else { return }
            if latest.kind == .move && latest.recoveryIndex == nil && latest.record.job.conflicts.isEmpty {
                await finishDirectoryMoves(&latest)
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
        let stale = FileTransfer.changed
        switch kind {
        case .createDirectory, .createFile, .moveToNewDirectory:
            if kind == .moveToNewDirectory && index != 0 { break }
            guard let target else { throw ActionFailure.rejected("相对路径无效。") }
            if !job.action.relativePaths.isEmpty {
                let relative = job.action.relativePaths[index]
                let destAddress = job.action.destination.address
                let isFolder = kind == .createDirectory
                try await BlockingIO.run(queue: .transfer) {
                    try FileTransfer.create(relative, under: LocalFiles.url(destAddress), folder: isFolder)
                }
            } else if kind == .createFile {
                try await FileTransfer.writeAsync(edits[job.id] ?? Data(), to: target)
            } else {
                try await BlockingIO.run(queue: .transfer) {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                }
            }
            return Output(url: target)
        case .saveEdit:
            guard let target, let data = edits[job.id], let original = job.versions[index] else { throw stale }
            let preserved = try await FileTransfer.writeAsync(data, to: target, replacing: original)
            return Output(url: target, preserved: preserved)
        case .trash:
            let store = trashStore
            let moved = try await BlockingIO.run(queue: .transfer) {
                try store.moveToTrash(LocalFiles.resolve(input))
            }
            return Output(url: moved)
        case .permanentDelete:
            let store = trashStore
            let review = reviews[job.id]
            let removedURL = try await BlockingIO.run(queue: .transfer) {
                let url = try LocalFiles.resolve(input)
                try store.removeReviewed(url, review: review)
                return url
            }
            if let ftp = try await BlockingIO.run(queue: .transfer, { try NetworkVolumes.check(removedURL)?.ftp }) {
                try await ftp.verify(removedURL, removed: true)
            }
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
        let url = try await BlockingIO.run(queue: .transfer) { try LocalFiles.resolve(input) }
        if kind == .createSymlink {
            try await BlockingIO.run(queue: .transfer) {
                try FileManager.default.createSymbolicLink(at: target, withDestinationURL: url)
            }
            return Output(url: target)
        }
        if job.choices[index] == .mergeDirectories {
            try await merge(job, index: index, from: url, into: target)
            return Output(url: target)
        }
        let moving = [.move, .moveToNewDirectory, .rename, .restore].contains(kind) && job.recoveryIndex == nil
        let replacing = job.choices[index] == .replace ? job.existing[index] : nil
        let sameVolume = try await BlockingIO.run(queue: .transfer) {
            try LocalFiles.metadata(url).st_dev == LocalFiles.metadata(target.deletingLastPathComponent()).st_dev
        }
        if moving && sameVolume {
            try await FileTransfer.publishAsync(url, to: target, replacing: replacing)
            return Output(url: target)
        }
        // Cross-volume deletion is authorized only for the original tree.
        // The last check uses unlink/rmdir on known entries, never a recursive remove.
        let store = trashStore
        let preflight = try await BlockingIO.run(queue: .transfer) {
            (
                removal: moving ? try store.captureDeleteReview([input], emptyTrash: false) : nil,
                targetCaps: VolumeCapabilities.of(target.deletingLastPathComponent())
            )
        }
        let removal = preflight.removal
        let targetCaps = preflight.targetCaps
        let verifyContent = job.action.verifyContent == true
        var preserved = true
        let inputKind = input.address.local.kind
        if inputKind == .file || inputKind == .directory {
            let jobID = job.id
            let copyRelay = ProgressRelay { [weak self] bytes in
                await self?.reportProgress(jobID, index: index, bytesDone: bytes)
            }
            let verifyRelay: ProgressRelay? = verifyContent ? ProgressRelay { [weak self] bytes in
                await self?.reportVerificationProgress(jobID, index: index, bytesDone: bytes)
            } : nil
            let onVerifyStart: (@Sendable (UInt64) async -> Void)? = verifyContent ? { @Sendable totalBytes in
                await copyRelay.finish()
                await self.beginVerification(jobID, index: index, totalBytes: totalBytes)
            } : nil
            let onVerifyProgress: (@Sendable (UInt64) -> Void)?
            if let verifyRelay {
                onVerifyProgress = { @Sendable bytes in verifyRelay.yield(bytes) }
            } else {
                onVerifyProgress = nil
            }
            do {
                let copyResult = try await FileTransfer.copy(
                    url,
                    to: target,
                    job: job,
                    index: index,
                    throttle: throttle,
                    verify: verifyContent,
                    expectedSourceVersion: job.versions[index],
                    onProgress: { copyRelay.yield($0) },
                    onVerifyStart: onVerifyStart,
                    onVerifyProgress: onVerifyProgress
                )
                await copyRelay.finish()
                if let verifyRelay {
                    await verifyRelay.finish()
                    endVerification(jobID, index: index)
                }
                preserved = copyResult.preserved
            } catch {
                await copyRelay.finish()
                await verifyRelay?.finish()
                if verifyContent { endVerification(jobID, index: index) }
                throw error
            }
        } else if inputKind == .symlink {
            guard replacing == nil else { throw stale }
            let stagedInfo = try await BlockingIO.run(queue: .transfer) { () -> (URL, FileTransfer.StagingEntry, String) in
                let files = FileManager.default
                let staged = FileTransfer.staging(at: target)
                let linkDestination = try files.destinationOfSymbolicLink(atPath: url.path)
                try files.createSymbolicLink(atPath: staged.path, withDestinationPath: linkDestination)
                let stage = try FileTransfer.StagingEntry(staged)
                return (staged, stage, linkDestination)
            }
            var stage = stagedInfo.1
            var disarmed = false
            defer {
                if !disarmed {
                    let cleanup = stage
                    Task { await BlockingIO.runNoThrow(queue: .transfer) { cleanup.cleanUp() } }
                }
            }
            do {
                if verifyContent {
                    beginVerification(job.id, index: index, totalBytes: 0)
                    defer { endVerification(job.id, index: index) }
                    let matched = try await BlockingIO.run(queue: .transfer) {
                        try FileManager.default.destinationOfSymbolicLink(atPath: stagedInfo.0.path) == stagedInfo.2
                    }
                    guard matched else { throw FileTransfer.verificationFailed }
                }
                try await verify(job, at: index)
                try await FileTransfer.publishAsync(stagedInfo.0, to: target)
                stage.disarm()
                disarmed = true
            } catch {
                let cleanup = stage
                disarmed = true
                await BlockingIO.runNoThrow(queue: .transfer) { cleanup.cleanUp() }
                throw error
            }
        } else {
            throw DirectoryFailure(.unsupported)
        }
        if moving {
            do {
                try await verify(job, at: index)
                if targetCaps.supportsPermissions && !preserved {
                    throw ActionFailure.rejected("副本权限不一致，已保留源文件。")
                }
                if !verifyContent {
                    try await BlockingIO.run(queue: .transfer) {
                        try FileTransfer.verifyTransferStructure(url, target)
                    }
                }
                if let targetFTP = try await BlockingIO.run(queue: .transfer, { try NetworkVolumes.check(target)?.ftp }) {
                    try await targetFTP.verify(target)
                }
                try Task.checkCancellation()
                try await BlockingIO.run(queue: .transfer) {
                    try store.removeReviewed(url, review: removal)
                }
                if let sourceFTP = try await BlockingIO.run(queue: .transfer, { try NetworkVolumes.check(url)?.ftp }) {
                    try await sourceFTP.verify(url, removed: true)
                }
            } catch {
                return Output(url: target, preserved: preserved, failure: "已保留副本。\(error.localizedDescription)")
            }
        }
        return Output(url: target, preserved: preserved)
    }

    /// Lightweight structural check before removing the source of a cross-volume move.
    static func verifyTransferStructure(_ from: URL, _ to: URL) throws {
        try FileTransfer.verifyTransferStructure(from, to)
    }

    /// A merged source can only be removed after all its children have
    /// finished. A skipped child or a concurrent addition leaves it intact.
    private func finishDirectoryMoves(_ job: inout Job) async {
        let candidates: [(Int, FolioActionSource)] = job.record.job.items.indices.reversed().compactMap { index in
            guard job.choices[index] == .mergeDirectories else { return nil }
            let item = job.record.job.items[index]
            guard item.state == .completed else { return nil }
            return (index, item.source)
        }
        guard !candidates.isEmpty else { return }
        let failed = await BlockingIO.run(queue: .transfer) { () -> [Int] in
            var result: [Int] = []
            for (index, src) in candidates {
                guard let url = try? LocalFiles.resolve(src), rmdir(url.path) == 0 else {
                    result.append(index)
                    continue
                }
            }
            return result
        }
        for index in failed {
            job.record.job.items[index].failure = "源文件夹已变化或仍有未移动的项目，已保留。"
        }
    }

    private func merge(_ job: Job, index: Int, from: URL, into: URL) async throws {
        let expected = job.existing[index]
        let currentSource = source
        let children = try await BlockingIO.run(queue: .transfer) { () -> [(resource: FolioResource, version: String, target: URL)] in
            guard try LocalFiles.version(at: into) == expected else {
                throw FileTransfer.changed
            }
            var entries: [(FolioResource, String, URL)] = []
            for file in try LocalFiles.children(of: from) {
                try BlockingIO.checkCancellation()
                let child = try LocalFiles.resource(at: file, source: currentSource)
                let version = try LocalFiles.version(at: file)
                entries.append((child, version, into.appending(path: file.lastPathComponent)))
            }
            return entries
        }
        guard var updated = jobs[job.id] else { throw FileTransfer.changed }
        for entry in children {
            let i = updated.record.job.items.count
            updated.record.job.items.append(.with {
                $0.index = UInt64(i)
                $0.source = entry.resource.archiveSource
                $0.state = .pending
            })
            updated.sources[i] = entry.resource
            updated.versions[i] = entry.version
            updated.targets[i] = entry.target
            updated.record.targets[UInt64(i)] = LocalFiles.path(of: entry.target)
        }
        try commit(&updated)
    }
}
