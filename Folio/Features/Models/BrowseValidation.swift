import Foundation

enum InvalidBrowse: Error, Equatable {
    case missing(String)
    case identity
    case address
    case window
    case query
    case errorCode
    case highlight
    case eventCursor
}

func validateID(_ id: String) throws {
    guard id.unicodeScalars.contains(where: { !$0.properties.isWhitespace }),
          !id.utf8.contains(0) else { throw InvalidBrowse.identity }
}

extension FolioSourceKey {
    func validate() throws {
        try validateID(instanceID)
        try validateID(sourceID)
    }
}

extension FolioResourceID {
    func validate() throws {
        guard hasSource else { throw InvalidBrowse.missing("source") }
        try source.validate()
        try validateID(objectID)
    }
}

extension FolioAddress {
    func validate() throws {
        switch value {
        case let .local(local):
            guard local.path.first == 0x2F, !local.path.contains(0) else { throw InvalidBrowse.address }
            switch local.kind {
            case .unspecified: throw InvalidBrowse.address
            default: break
            }
        case let .virtual(location):
            try validateID(location.key)
            switch location.kind {
            case .unspecified: throw InvalidBrowse.address
            default: break
            }
        case let .archiveMember(member):
            try validateID(member.archiveID)
            guard !member.member.isEmpty else { throw InvalidBrowse.address }
        case nil:
            throw InvalidBrowse.missing("address.value")
        }
    }
}

extension FolioLocation {
    func validate() throws {
        guard hasSource else { throw InvalidBrowse.missing("source") }
        guard hasAddress else { throw InvalidBrowse.missing("address") }
        try source.validate()
        try address.validate()
    }
}

extension FolioResource {
    func validate() throws {
        guard hasID else { throw InvalidBrowse.missing("id") }
        guard hasAddress else { throw InvalidBrowse.missing("address") }
        try id.validate()
        try address.validate()
    }
}

extension DirectoryPageQuery {
    func validate() throws {
        guard hasLocation else { throw InvalidBrowse.missing("location") }
        guard hasWindow else { throw InvalidBrowse.missing("window") }
        guard window.offset >= 0, window.limit > 0,
              window.offset <= Int64.max - Int64(window.limit) else { throw InvalidBrowse.window }
        guard visibility.rules.count <= 64 else { throw InvalidBrowse.query }
        for rule in visibility.rules {
            guard (1...1024).contains(rule.pattern.utf8.count), !rule.pattern.utf8.contains(0),
                  rule.kind != .unspecified else { throw InvalidBrowse.query }
        }
        try location.validate()
    }
}

extension FolioBrowseError {
    fileprivate func validate() throws {
        switch self {
        case .unspecified: throw InvalidBrowse.errorCode
        default: break
        }
    }
}

extension FolioDirectoryEntry {
    fileprivate func validate() throws {
        guard hasResource else { throw InvalidBrowse.missing("resource") }
        try resource.validate()
        guard !highlights.isEmpty else { return }
        let bytes = resource.displayName.utf8
        func boundary(_ offset: UInt32) -> Bool {
            guard let index = bytes.index(bytes.startIndex, offsetBy: Int(offset), limitedBy: bytes.endIndex)
            else { return false }
            return index == bytes.endIndex || bytes[index] & 0xC0 != 0x80
        }
        var previous: UInt32 = 0
        for range in highlights {
            guard range.start >= previous, range.start < range.end,
                  boundary(range.start), boundary(range.end) else { throw InvalidBrowse.highlight }
            previous = range.end
        }
    }
}

extension FolioDirectoryPage {
    func validate() throws {
        guard hiddenCount >= 0, offset >= 0, total >= offset,
              entries.count <= total - offset,
              !hasLocatedIndex || (0..<total).contains(locatedIndex)
        else { throw InvalidBrowse.window }
        guard hasDirectory else { throw InvalidBrowse.missing("directory") }
        try directory.validate()
        if hasEventCursor { try eventCursor.validate() }
        for entry in entries { try entry.validate() }
        for failure in failures {
            try failure.error.validate()
            if failure.hasLocation { try failure.location.validate() }
        }
    }
}

extension FlatDirectoryQuery {
    func validate() throws {
        guard hasLocation else { throw InvalidBrowse.missing("location") }
        _ = try location.directoryComponents()
        for path in excludedDirectories {
            let parts = path.split(separator: 0x2F, omittingEmptySubsequences: false)
            guard !path.contains(0), parts.allSatisfy({
                !$0.isEmpty && $0 != Data(".".utf8) && $0 != Data("..".utf8)
            }) else { throw InvalidBrowse.query }
        }
        for suffix in fileExtensions {
            guard !suffix.isEmpty, !suffix.utf8.contains(where: { [0, 0x2E, 0x2F].contains($0) })
            else { throw InvalidBrowse.query }
        }
    }
}

extension FolioFlatBatch {
    func validate(for request: FlatDirectoryQuery) throws {
        let root = try request.location.directoryComponents()
        func check(_ source: FolioSourceKey, _ address: FolioAddress, failure: Bool) throws {
            guard source.matches(request.location.source) else { throw InvalidBrowse.identity }
            guard case let .local(local) = address.value else { throw InvalidBrowse.address }
            let parts = local.path.split(separator: 0x2F)
            let depth = parts.count - root.count
            guard parts.starts(with: root), !parts.contains(Data("..".utf8)),
                  !parts.contains(Data(".".utf8)), failure || depth > 0,
                  !request.hasMaxDepth || depth <= Int(request.maxDepth)
            else { throw InvalidBrowse.address }
        }
        for entry in entries {
            try entry.validate()
            try check(entry.id.source, entry.address, failure: false)
            switch entry.address.local.kind {
            case .directory where request.mode != .files, .file where request.mode != .emptyDirectories:
                break
            default:
                throw InvalidBrowse.address
            }
        }
        for error in failures {
            try error.error.validate()
            if error.hasLocation {
                try error.location.validate()
                try check(error.location.source, error.location.address, failure: true)
            }
        }
    }
}

extension DirectorySizeQuery {
    func validate() throws {
        guard hasLocation else { throw InvalidBrowse.missing("location") }
        _ = try location.directoryComponents()
    }
}
