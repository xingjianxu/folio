import Foundation

struct FolioHistoryRecord: ModelValue {
    var job: FolioJobSnapshot = FolioJobSnapshot()
    private var _finishedUnixMillis: Int64?
    var finishedUnixMillis: Int64 {
        get { _finishedUnixMillis ?? 0 }
        set { _finishedUnixMillis = newValue }
    }
    var hasFinishedUnixMillis: Bool { _finishedUnixMillis != nil }
    var targets: Dictionary<UInt64,Data> = .init()
}

struct FolioHistoryStep: ModelValue {
    var jobID: String = ""
    var index: UInt64 = 0
    var redo: Bool = false
}

struct FolioDirectoryHistory: ModelValue {
    var path: Data = Data()
    var retentionMillis: UInt64 = 0
    var inheritedFrom: Data = Data()
}

struct FolioSafetyRestore: ModelValue {
    var path: Data = Data()
    var expiresUnixMillis: Int64 = 0
}

struct FolioUndoAvailability: ModelValue {
    var inverse: FolioActionKind = .unspecified
    var reason: FolioUndoAvailability.Reason = .unspecified
    enum Reason: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case available = 1
        case unsupported = 2
        case incomplete = 3
        case changed = 4
        case occupied = 5
        case unverifiedTree = 6
        case renamedMove = 7
        case trashUnavailable = 8
        case alreadyReversed = 9
        init() { self = .unspecified }
    }
}

struct FolioTrashVolume: ModelValue {
    var deviceID: Data = Data()
    var displayName: String = ""
    var entries: [FolioTrashEntry] = []
    private var _error: FolioBrowseError?
    var error: FolioBrowseError {
        get { _error ?? .unspecified }
        set { _error = newValue }
    }
    var hasError: Bool { _error != nil }
}

struct FolioTrashEntry: ModelValue {
    private var _resource: FolioResource?
    var resource: FolioResource {
        get { _resource ?? FolioResource() }
        set { _resource = newValue }
    }
    var hasResource: Bool { _resource != nil }
    mutating func clearResource() { _resource = nil }
    private var _original: FolioLocation?
    var original: FolioLocation {
        get { _original ?? FolioLocation() }
        set { _original = newValue }
    }
    var hasOriginal: Bool { _original != nil }
    private var _deletedUnixMillis: Int64?
    var deletedUnixMillis: Int64 {
        get { _deletedUnixMillis ?? 0 }
        set { _deletedUnixMillis = newValue }
    }
    var hasDeletedUnixMillis: Bool { _deletedUnixMillis != nil }
}

struct FolioEditHeader: ModelValue {
    var requestID: String = ""
    private var _source: FolioActionSource?
    var source: FolioActionSource {
        get { _source ?? FolioActionSource() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var expectedVersion: Data = Data()
    var sizeBytes: UInt64 = 0
}
