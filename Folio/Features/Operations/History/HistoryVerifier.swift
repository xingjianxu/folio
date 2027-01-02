import CryptoKit
import Darwin
import Foundation

/// Handles undo version fingerprinting, availability checks, safety backups,
/// and expired backup cleanup off the `FileScheduler` actor.
struct HistoryVerifier: Sendable {
    let directory: URL
    let source: FolioSourceKey

    static func purgeExpiredBackups(in directory: URL, job: inout ScheduledFileJob) -> Bool {
        let folder = directory.appending(path: "safety")
        let now = ScheduledFileJob.now
        let previous = job.safety.count
        for (index, copy) in job.safety where copy.expires <= now {
            guard let expected = copy.backupVersion,
                  UUID(uuidString: copy.contents.lastPathComponent) != nil,
                  copy.contents.deletingLastPathComponent().path == folder.path,
                  let info = try? LocalFiles.metadata(folder), info.st_mode & S_IFMT == S_IFDIR,
                  (try? LocalFiles.version(at: copy.contents)) == expected,
                  unlink(copy.contents.path) == 0 else { continue }
            job.safety.removeValue(forKey: index)
        }
        return previous != job.safety.count
    }

    /// A rename changes ctime. Use stable object identity, size and nanosecond mtime
    /// (plus recursive child metadata fingerprints for directories) so undo detects external
    /// edits without re-reading multi-gigabyte file payloads for SHA-256 on every operation.
    static func historyVersion(_ url: URL) throws -> String {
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
                try BlockingIO.checkCancellation()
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

    func checkUndoAvailability(job: ScheduledFileJob, reversed: Set<UInt64>) throws -> [FolioUndoAvailability] {
        try job.record.job.items.map { item in
            try BlockingIO.checkCancellation()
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
            default:
                check.reason = .unsupported
                return check
            }
            do {
                let url = try LocalFiles.resolve(item.output.archiveSource)
                guard try Self.historyVersion(url) == job.outputVersions[index] else {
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
            } catch {
                check.reason = .changed
            }
            return check
        }
    }

    func makeBackup(of url: URL, duration: UInt64) throws -> SavedVersion {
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
                            expires: ScheduledFileJob.now + Int64(duration), backupVersion: version)
    }

    func verifyBackup(_ copy: SavedVersion) throws -> Bool {
        guard copy.expires > ScheduledFileJob.now,
              (try? LocalFiles.version(at: copy.file)) == copy.version,
              try FileTransfer.digest(copy.contents) == copy.digest else {
            return false
        }
        return true
    }

    func stageBackupCopy(_ copy: SavedVersion) throws -> (temporary: URL, stage: FileTransfer.StagingEntry) {
        let temporary = FileTransfer.staging(at: copy.file)
        try FileManager.default.copyItem(at: copy.contents, to: temporary)
        let stage = try FileTransfer.StagingEntry(temporary)
        var handoff = false
        defer { if !handoff { stage.cleanUp() } }
        guard try FileTransfer.digest(temporary) == copy.digest else { throw FileTransfer.changed }
        handoff = true
        return (temporary, stage)
    }
}
