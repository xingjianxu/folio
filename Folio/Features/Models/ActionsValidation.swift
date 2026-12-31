import Foundation

enum InvalidAction: Error, Equatable {
    case kind, archiveOptions, sources, destination, instance, name, content, jobKey, progress, result
}

private func checkInstance(_ actual: String, _ expected: String) throws {
    guard actual.utf8.elementsEqual(expected.utf8) else { throw InvalidAction.instance }
}

private extension FolioActionSource {
    func validate(in instance: String, member: Bool = false) throws {
        guard hasID, hasAddress, (try? id.validate()) != nil, (try? address.validate()) != nil
        else { throw InvalidAction.sources }
        try checkInstance(id.source.instanceID, instance)
        if member {
            guard case .archiveMember = address.value else { throw InvalidAction.sources }
            return
        }
        guard case let .local(local) = address.value else { throw InvalidAction.sources }
        let parts = local.path.split(separator: 0x2F).filter { $0 != Data(".".utf8) }
        guard !parts.isEmpty, !parts.contains(Data("..".utf8)) else { throw InvalidAction.sources }
    }
}

private extension FolioActionKind {
    var editsArchive: Bool {
        self == .addToArchive || self == .removeFromArchive || self == .renameArchiveMember
    }

    var creates: Bool { self == .createFile || self == .createDirectory }

    func validate() throws {
        switch self {
        case .unspecified: throw InvalidAction.kind
        default: break
        }
    }
}

extension FileActionPlan {
    static let initialContentLimit = 4_000_000

    func validate() throws {
        try validateID(instanceID)
        try validateID(requestID)
        try kind.validate()
        // These operations require a live edit session or a reviewed selection.
        guard kind != .saveEdit, kind != .permanentDelete else { throw InvalidAction.kind }
        let namedCopy = kind == .copy && hasName
        if hasResultSelection {
            let result = resultSelection
            let excluded = result.excludedRows
            guard (kind == .copy || kind == .move), !hasName, sources.isEmpty,
                  result.hasDirectoryID, (try? result.directoryID.validate()) != nil,
                  result.total > Int64(excluded.count),
                  excluded.allSatisfy({ $0 >= 0 && $0 < result.total }),
                  zip(excluded, excluded.dropFirst()).allSatisfy({ $0 < $1 })
            else { throw InvalidAction.sources }
            try checkInstance(result.directoryID.source.instanceID, instanceID)
        }
        guard sources.isEmpty == (kind.creates || hasResultSelection),
              !(kind == .rename || kind == .renameArchiveMember || namedCopy) || sources.count == 1,
              kind != .addToArchive || sources.count == 2
        else { throw InvalidAction.sources }
        let extracting = kind == .copy && sources.first?.address.archiveMember.member.isEmpty == false
        for (index, source) in sources.enumerated() {
            let adding = kind == .addToArchive && index == 1
            let member = extracting || (kind.editsArchive && !adding)
            try source.validate(in: instanceID, member: member)
            if member {
                let entry = source.address.archiveMember
                guard entry.archiveID.utf8.elementsEqual(sources[0].address.archiveMember.archiveID.utf8),
                      kind == .addToArchive ? entry.member.last == 0x2F : (namedCopy || entry.member != Data([0x2F]))
                else { throw InvalidAction.sources }
            } else if (adding || kind == .createSymlink) && ![.file, .directory].contains(source.address.local.kind) {
                throw InvalidAction.sources
            }
        }
        let archive = kind == .createArchive
        guard !hasArchiveOptions || (archive && archiveOptions.level <= 9
              && !(1..<65536).contains(archiveOptions.volumeBytes) && !(archiveOptions.perDirectory && hasName)
              && (archiveOptions.format.supportsEncryption || (!archiveOptions.encrypted && archiveOptions.volumeBytes == 0))
              && (archiveOptions.hideNames != true || (archiveOptions.encrypted && archiveOptions.format == .seven))
              && (archiveOptions.quickZIP != true || (archiveOptions.format == .zip && !archiveOptions.encrypted
                  && archiveOptions.volumeBytes == 0 && !archiveOptions.perDirectory && archiveOptions.method == "Deflate"))
              && (archiveOptions.method.map(archiveOptions.format.methods.contains) ?? true))
        else { throw InvalidAction.archiveOptions }
        if archive {
            for source in sources {
                let entry = source.address.local.kind
                guard entry == .directory || (entry == .file && !archiveOptions.perDirectory)
                else { throw InvalidAction.sources }
            }
        }
        guard kind == .restore || hasDestination == (archive || kind.creates || kind == .createSymlink
                                                   || kind == .copy || kind == .move || kind == .moveToNewDirectory)
        else { throw InvalidAction.destination }
        if hasDestination {
            guard (try? destination.directoryComponents()) != nil else { throw InvalidAction.destination }
            try checkInstance(destination.source.instanceID, instanceID)
        }
        guard relativePaths.isEmpty || kind.creates,
              archive || hasName == ((kind.creates && relativePaths.isEmpty) || kind == .rename || kind == .renameArchiveMember || kind == .moveToNewDirectory || namedCopy),
              kind != .renameArchiveMember || !name.utf8.contains(0x5C),
              !hasName || (!name.isEmpty && name != "." && name != ".."
                           && !name.utf8.contains(0) && !name.utf8.contains(0x2F))
        else { throw InvalidAction.name }
        guard !hasInitialContent || (kind == .createFile && hasName &&
              (1...Self.initialContentLimit).contains(initialContent.count)) else { throw InvalidAction.content }
    }
}

extension FolioJobSummary {
    func validate() throws {
        try validateID(instanceID)
        try validateID(requestID)
        try validateID(jobID)
        try kind.validate()
        switch state {
        case .unspecified: throw InvalidAction.result
        default: break
        }
        guard !hasBytesTotal || bytesDone <= bytesTotal else { throw InvalidAction.progress }
    }
}

extension FolioJobSnapshot {
    func validate() throws {
        guard hasSummary else { throw InvalidAction.result }
        try summary.validate()
        var seen = Set<UInt64>()
        let grouped = summary.kind == .moveToNewDirectory
        if grouped && (items.count < 2 || items.first?.index != 0) { throw InvalidAction.result }
        for item in items {
            let creates = summary.kind.creates || (grouped && item.index == 0)
            guard seen.insert(item.index).inserted, item.hasSource != creates
            else { throw InvalidAction.result }
            switch item.state {
            case .unspecified: throw InvalidAction.result
            default: break
            }
            guard !item.hasBytesTotal || item.bytesDone <= item.bytesTotal
            else { throw InvalidAction.progress }
            if item.hasSource {
                let extracting = summary.kind == .copy && !item.source.address.archiveMember.member.isEmpty
                try item.source.validate(in: summary.instanceID, member: extracting || summary.kind.editsArchive)
            }
            if item.hasOutput {
                try item.output.validate()
                try checkInstance(item.output.id.source.instanceID, summary.instanceID)
            }
            if item.hasConflict {
                guard item.state == .waiting else { throw InvalidAction.result }
                try validateID(item.conflict.conflictID)
                try item.conflict.existing.validate()
                try checkInstance(item.conflict.existing.id.source.instanceID, summary.instanceID)
            }
            if item.hasRecoveryLocation {
                try item.recoveryLocation.validate()
                try checkInstance(item.recoveryLocation.source.instanceID, summary.instanceID)
            }
        }
    }
}
