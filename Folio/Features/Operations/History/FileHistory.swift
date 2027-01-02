import CryptoKit
import Foundation

extension ScheduledFileJob {
    mutating func purgeExpiredBackups(in directory: URL) -> Bool {
        let folder = directory.appending(path: "safety")
        let now = Self.now
        let previous = safety.count
        for (index, copy) in safety where copy.expires <= now {
            guard let expected = copy.backupVersion,
                  UUID(uuidString: copy.contents.lastPathComponent) != nil,
                  copy.contents.deletingLastPathComponent().path == folder.path,
                  let info = try? LocalFiles.metadata(folder), info.st_mode & S_IFMT == S_IFDIR,
                  (try? LocalFiles.version(at: copy.contents)) == expected,
                  unlink(copy.contents.path) == 0 else { continue }
            safety.removeValue(forKey: index)
        }
        return previous != safety.count
    }
}

extension FileScheduler {
    func history(latestOnly: Bool) -> [FolioHistoryRecord] {
        let finished = order.reversed().compactMap { jobs[$0]?.record }.filter(\.hasFinishedUnixMillis)
            .sorted { $0.finishedUnixMillis > $1.finishedUnixMillis }
        return latestOnly ? Array(finished.prefix(1)) : finished
    }

    /// A rename changes ctime. Use stable object identity, size and nanosecond mtime
    /// (plus recursive child metadata fingerprints for directories) so undo detects external
    /// edits without re-reading multi-gigabyte file payloads for SHA-256 on every operation.
    func historyVersion(_ url: URL) throws -> String {
        let info = try LocalFiles.metadata(url)
        let path = LocalFiles.path(of: url)
        let identity = LocalFiles.identity(info, path: path)
        let modified = "\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            return "file/\(identity)/\(info.st_size)/\(modified)"
        case S_IFDIR:
            let names = try LocalFiles.names(in: url).sorted()
            var hash = SHA256()
            for name in names {
                try Task.checkCancellation()
                hash.update(data: Data(name.utf8))
                hash.update(data: Data([0]))
                hash.update(data: Data(try historyVersion(url.appending(path: name)).utf8))
                hash.update(data: Data([0]))
            }
            return "dir/\(identity)/\(modified)/\(Data(hash.finalize()).base64EncodedString())"
        case S_IFLNK:
            let destination = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            return "lnk/\(identity)/\(destination)"
        default:
            return "other/\(identity)/\(modified)"
        }
    }

    func historyChecks(_ summary: FolioJobSummary) throws -> [FolioUndoAvailability] {
        guard let job = jobs[summary.jobID], job.record.job.summary == summary, !job.active else {
            throw ActionFailure.rejected("操作历史已变化，请刷新。")
        }
        let reversed = Set(jobs.values.compactMap { next -> UInt64? in
            let item = next.record.job.summary.historyStep
            return item.jobID == job.id && ![.failed, .cancelled].contains(next.state) ? item.index : nil
        })
        return job.record.job.items.map { item in
            var check = FolioUndoAvailability()
            if reversed.contains(item.index) {
                check.reason = .alreadyReversed
                return check
            }
            let index = Int(item.index)
            guard item.state == .completed, item.hasSource, item.hasOutput,
                  job.choices[index] == nil, item.source.address.archiveMember.member.isEmpty else {
                check.reason = .unsupported
                return check
            }
            let kind: FolioActionKind
            switch job.kind {
            case .rename: kind = .rename
            case .move, .moveToNewDirectory: kind = .move
            case .copy, .restore: kind = .trash
            case .trash: kind = .restore
            default: check.reason = .unsupported; return check
            }
            do {
                let url = try LocalFiles.resolve(item.output.archiveSource)
                guard try historyVersion(url) == job.outputVersions[index] else {
                    check.reason = .changed
                    return check
                }
                let original = try LocalFiles.url(item.source.address)
                if kind != .trash {
                    guard (try? LocalFiles.metadata(original)) == nil else {
                        check.reason = .occupied
                        return check
                    }
                    if kind == .move && original.lastPathComponent != url.lastPathComponent {
                        check.reason = .renamedMove
                        return check
                    }
                }
                guard kind != .trash || item.output.capabilities.restore else {
                    check.reason = .trashUnavailable
                    return check
                }
                check.inverse = kind
                check.reason = .available
            } catch { check.reason = .changed }
            return check
        }
    }

    func reverse(_ summary: FolioJobSummary, index: UInt64, inverse: FolioActionKind) throws -> FolioJobSnapshot {
        let checks = try historyChecks(summary)
        guard index < checks.count, let job = jobs[summary.jobID] else { throw ActionFailure.invalidResponse }
        let check = checks[Int(index)]
        guard check.reason == .available, check.inverse == inverse else {
            throw ActionFailure.rejected(check.reason.explanation)
        }
        let item = job.record.job.items[Int(index)]
        let original = try LocalFiles.url(item.source.address)
        var action = FileActionPlan()
        action.instanceID = source.instanceID
        action.requestID = UUID().uuidString
        action.kind = inverse
        action.sources = [item.output.archiveSource]
        if inverse == .move {
            let folder = try LocalFiles.resource(at: original.deletingLastPathComponent(), source: source)
            action.destination.source = source
            action.destination.address = folder.address
        }
        if inverse == .rename { action.name = original.lastPathComponent }
        let step = FolioHistoryStep(jobID: summary.jobID, index: index, redo: summary.hasHistoryStep && !summary.historyStep.redo)
        return try enqueue(action, reversing: step)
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

    func captureSafety(_ job: inout Job, _ index: Int) throws {
        let url: URL
        switch job.kind {
        case .trash, .permanentDelete, .saveEdit:
            url = try LocalFiles.resolve(job.record.job.items[index].source)
        default:
            let editing = [.addToArchive, .renameArchiveMember, .removeFromArchive].contains(job.kind)
            guard editing || job.choices[index] == .replace, let target = job.targets[index] else { return }
            url = target
        }
        let network = try NetworkVolumes.check(url, writing: true)
        let protectReplacement = network != nil && ![.trash, .permanentDelete].contains(job.kind)
        let defaultBackup: UInt64? = protectReplacement ? 7 * 86_400_000 : nil
        guard let duration = retention(for: url)?.1 ?? defaultBackup,
              try LocalFiles.resource(at: url, source: source).address.local.kind == .file else { return }
        job.safety[index] = try makeBackup(of: url, duration: duration)
    }

    private func makeBackup(of url: URL, duration: UInt64) throws -> SavedVersion {
        let folder = directory.appending(path: "safety")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try LocalFiles.metadata(folder).st_mode & S_IFMT == S_IFDIR else { throw FileTransfer.changed }
        let backup = folder.appending(path: UUID().uuidString)
        try FileManager.default.copyItem(at: url, to: backup)
        var entry = try FileTransfer.StagingEntry(backup)
        defer { entry.cleanUp() }
        let digest = try FileTransfer.digest(backup)
        guard try FileTransfer.digest(url) == digest else { throw FileTransfer.changed }
        let version = try LocalFiles.version(at: backup)
        entry.disarm()
        return SavedVersion(file: url, contents: backup, digest: digest, version: nil,
                            expires: Job.now + Int64(duration), backupVersion: version)
    }

    func safety(_ summary: FolioJobSummary, index: UInt64, restore: Bool) async throws -> FolioSafetyRestore {
        guard let job = jobs[summary.jobID], job.record.job.summary == summary,
              index < job.record.job.items.count, job.record.job.items[Int(index)].state == .completed,
              let copy = job.safety[Int(index)], copy.expires > Job.now,
              (try? LocalFiles.version(at: copy.file)) == copy.version,
              try FileTransfer.digest(copy.contents) == copy.digest else {
            throw ActionFailure.rejected("没有可用的旧内容，或文件已更改。")
        }
        if restore {
            var protection: SavedVersion?
            if try NetworkVolumes.check(copy.file, writing: true) != nil {
                try await NetworkFileSafety.confirm(copy.file)
                guard try LocalFiles.version(at: copy.file) == copy.version else { throw FileTransfer.changed }
                protection = try makeBackup(of: copy.file, duration: 7 * 86_400_000)
            }
            let temporary = FileTransfer.staging(at: copy.file)
            try FileManager.default.copyItem(at: copy.contents, to: temporary)
            var stage = try FileTransfer.StagingEntry(temporary)
            defer { stage.cleanUp() }
            guard try FileTransfer.digest(temporary) == copy.digest else { throw FileTransfer.changed }
            do {
                try NetworkFileSafety.$replacement.withValue(protection) {
                    try FileTransfer.publish(temporary, to: copy.file, replacing: copy.version)
                }
                stage.disarm()
                if let protection, try LocalFiles.version(at: protection.contents) == protection.backupVersion {
                    try FileManager.default.removeItem(at: protection.contents)
                }
            } catch {
                if let protection {
                    throw ActionFailure.rejected("\(error.localizedDescription) 本机备份位于 \(protection.contents.path)")
                }
                throw error
            }
        }
        return FolioSafetyRestore(path: LocalFiles.path(of: copy.file), expiresUnixMillis: copy.expires)
    }

    func original(_ input: FolioActionSource) -> URL? {
        for id in order.reversed() {
            guard let job = jobs[id], job.kind == .trash else { continue }
            if let item = job.record.job.items.first(where: {
                $0.state == .completed && $0.hasOutput && $0.output.archiveSource == input
            }) { return try? LocalFiles.url(item.source.address) }
        }
        return nil
    }

    private var isolatedTrash: Bool {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        return env["FOLIO_TEST_TRASH_DATA_DIR"] == directory.path || env["FOLIO_TEST_DATA_DIR"] == directory.path ||
            env["XCTestConfigurationFilePath"] != nil || env["XCTestSessionIdentifier"] != nil
        #else
        return false
        #endif
    }

    func trashFolders() -> [(String, URL)] {
        if isolatedTrash { return ["Studio", "Archive"].map { ($0, directory.appending(path: $0)) } }
        let files = FileManager.default
        let roots = files.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        var bins = [("/", URL.homeDirectory.appending(path: ".Trash"))]
        var paths: Set<String> = [bins[0].1.path]
        for url in roots {
            guard let bin = try? files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false),
                  paths.insert(bin.path).inserted else { continue }
            bins.append((url.lastPathComponent, bin))
        }
        return bins
    }

    func moveToTrash(_ url: URL) throws -> URL {
        let files = FileManager.default
        if isolatedTrash {
            let bin = directory.appending(path: "Studio")
            try files.createDirectory(at: bin, withIntermediateDirectories: true)
            let urlInTrash = bin.appending(path: url.lastPathComponent)
            let target = files.fileExists(atPath: urlInTrash.path) ? Self.freeName(urlInTrash) : urlInTrash
            try FileTransfer.publish(url, to: target)
            return target
        }
        var result: NSURL?
        try files.trashItem(at: url, resultingItemURL: &result)
        guard let result else { throw ActionFailure.rejected("已移入废纸篓，无法确定还原位置。") }
        return result as URL
    }

    func trash() throws -> TrashListing {
        var listing = TrashListing(source: source)
        var known: [FolioActionSource: (FolioAddress, Int64)] = [:]
        for id in order {
            guard let job = jobs[id], job.kind == .trash else { continue }
            for item in job.record.job.items where item.hasOutput {
                known[item.output.archiveSource] = (item.source.address, job.record.finishedUnixMillis)
            }
        }
        for (label, folder) in trashFolders() {
            var volume = FolioTrashVolume()
            volume.deviceID = LocalFiles.path(of: folder)
            volume.displayName = label
            do {
                let contents = try LocalFiles.children(of: folder)
                for child in contents where child.lastPathComponent != ".DS_Store" {
                    try Task.checkCancellation()
                    var entry = FolioTrashEntry()
                    entry.resource = try LocalFiles.resource(at: child, source: source)
                    if let (origin, time) = known[entry.resource.archiveSource] {
                        entry.original.source = source
                        entry.original.address = origin
                        entry.deletedUnixMillis = time
                    }
                    volume.entries.append(entry)
                }
            } catch CocoaError.fileReadNoSuchFile {
                volume.error = .unsupported
            } catch CocoaError.fileReadNoPermission {
                volume.error = .accessDenied
            } catch { volume.error = .io }
            try listing.append(volume)
        }
        if isolatedTrash { try listing.append(.with {
            $0.deviceID = Data("ReadOnly".utf8)
            $0.displayName = "ReadOnly"
            $0.error = .unsupported
        }) }
        return listing
    }
}
