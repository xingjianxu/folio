import CryptoKit
import Darwin
import Foundation

@MainActor
struct InspectorRelinkClient {
    let context: FolioContext
    let source: FolioSourceKey

    func list(folioID: String?, after: String? = nil) async throws -> PendingRelinks {
        try await context.information.pendingFiles(id: folioID, after: after)
    }

    func location(for url: URL, kind: FolioLocalAddress.Kind) throws -> FolioLocation {
        let path = url.withUnsafeFileSystemRepresentation { bytes in
            bytes.map { Data(bytes: $0, count: strlen($0)) }
        }
        guard url.isFileURL, let path, path.first == 0x2F else { throw InspectorFailure.invalidReply }
        return .with {
            $0.source = source
            $0.address.local.kind = kind
            $0.address.local.path = path
        }
    }

    func inspect(_ location: FolioLocation, for original: FolioPendingRelinkRecord, fingerprint: Bool) async throws -> FolioRelinkCandidate {
        try await context.information.inspect(location, original: original, fingerprint: fingerprint)
    }

    func confirm(_ candidate: FolioRelinkCandidate, for original: FolioPendingRelinkRecord) async throws -> FolioInspectorRelationTarget {
        try await context.information.relink(candidate, original: original)
    }
}

extension FileInformation {
    private func pending(_ id: String) -> FolioPendingRelinkRecord? {
        guard let file = catalog.files[id], catalog.current(id) == nil else { return nil }
        return .with {
            $0.folioID = id
            $0.lastLocation.source = source
            $0.lastLocation.address = file.resource.address
            $0.updatedMs = file.updatedMS
            $0.hints = .init()
            if file.resource.hasSizeBytes { $0.hints.sizeBytes = file.resource.sizeBytes }
            if file.resource.hasModifiedUnixMillis {
                let (value, overflow) = file.resource.modifiedUnixMillis.multipliedReportingOverflow(by: 1_000_000)
                if !overflow { $0.hints.modifiedNs = value }
            }
        }
    }

    func pendingFiles(id selected: String?, after: String?) throws -> PendingRelinks {
        try open()
        var result = PendingRelinks()
        for id in catalog.files.keys.sorted() where id > (after ?? "") && (selected == nil || id == selected) {
            try Task.checkCancellation()
            guard let record = pending(id) else { continue }
            if result.records.count == 128 {
                if let last = result.records.last { result.nextAfterFolioID = last.folioID }
                break
            }
            result.records.append(record)
        }
        return result
    }

    func inspect(_ location: FolioLocation, original: FolioPendingRelinkRecord, fingerprint: Bool) async throws -> FolioRelinkCandidate {
        try open()
        guard location.source == source, pending(original.folioID) == original else { throw InformationError.stale }
        let source = self.source
        let candidate = try await BackgroundIO.run { flag in
            try flag.check()
            let url = try LocalFiles.url(location.address)
            let resource = try LocalFiles.resource(at: url, source: source)
            guard resource.address.local.kind == original.lastLocation.address.local.kind else { throw InformationError.invalid }
            let version = try LocalFiles.version(at: url)
            let info = try LocalFiles.metadata(url)
            var candidate = FolioRelinkCandidate()
            candidate.resource = resource
            candidate.changedSeconds = Int64(info.st_ctimespec.tv_sec)
            candidate.changedNanoseconds = Int64(info.st_ctimespec.tv_nsec)
            candidate.hints = .init()
            if resource.hasSizeBytes { candidate.hints.sizeBytes = resource.sizeBytes }
            let (value, overflow) = Int64(info.st_mtimespec.tv_sec).multipliedReportingOverflow(by: 1_000_000_000)
            if !overflow { candidate.hints.modifiedNs = value + Int64(info.st_mtimespec.tv_nsec) }
            if fingerprint && resource.address.local.kind == .file {
                let fd = url.withUnsafeFileSystemRepresentation { $0.map { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1 }
                guard fd >= 0 else { throw InformationError.unavailable }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? file.close() }
                var opened = stat()
                guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
                      opened.st_mode & S_IFMT == S_IFREG else { throw InformationError.stale }
                var digest = SHA256()
                while let block = try file.read(upToCount: 1 << 20), !block.isEmpty {
                    try flag.check()
                    digest.update(data: block)
                }
                candidate.hints.contentSha256 = Data(digest.finalize())
            }
            guard try LocalFiles.version(at: url) == version else { throw InformationError.stale }
            return candidate
        }
        try Task.checkCancellation()
        guard pending(original.folioID) == original else { throw InformationError.stale }
        if let existingID = catalog.folioID(for: candidate.resource.id), existingID != original.folioID {
            throw InformationError.duplicates
        }
        return candidate
    }

    func relink(_ candidate: FolioRelinkCandidate, original: FolioPendingRelinkRecord) async throws -> FolioInspectorRelationTarget {
        let location = FolioLocation.with { $0.source = source; $0.address = candidate.resource.address }
        guard try await inspect(location, original: original, fingerprint: candidate.hints.hasContentSha256) == candidate else {
            throw InformationError.stale
        }
        try change { $0.update(original.folioID, to: candidate.resource) }
        return catalog.target(.init(kind: .file, id: original.folioID))
    }
}
