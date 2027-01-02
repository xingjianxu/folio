import Foundation

struct FolioJobSnapshot: ModelValue {
    private var _summary: FolioJobSummary?
    var summary: FolioJobSummary {
        get { _summary ?? FolioJobSummary() }
        set { _summary = newValue }
    }
    var items: [FolioJobItemResult] = []
    private var _failure: String?
    var failure: String {
        get { _failure ?? String() }
        set { _failure = newValue }
    }
    var hasFailure: Bool { _failure != nil }
    var controls: [FolioJobControl] = []
    var recoveryPending: Bool = false
    // Live list presentation is independent of the task panel's item limit.
    var copyTargets: [CopyTarget]?
}

struct CopyTarget: Codable, Hashable, Sendable {
    enum Status: Codable, Hashable, Sendable {
        case waiting
        case copying(Double?)
        case verifying(Double?)
        case failed(Date, String)
    }

    let url: URL
    let isDirectory: Bool
    let status: Status

    var name: String { url.lastPathComponent }
}

struct FolioRecoveryQuery: ModelValue {
    var instanceID: String = ""
    var jobID: String = ""
    var revision: UInt64 = 0
}

struct FolioRecoveryEntry: ModelValue {
    var index: UInt64 = 0
    private var _source: FolioAddress?
    var source: FolioAddress {
        get { _source ?? FolioAddress() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var target: Data = Data()
    var state: FolioRecoveryEntry.State = .unspecified
    var targetVersion: String = ""
    enum State: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case waitingForSource = 1
        case canResume = 2
        case redoArchive = 3
        case conflict = 4
        case overwrite = 5
        case delete = 6
        case moveSourceRemoval = 7
        case uncertain = 8
        init() { self = .unspecified }
    }
}

struct FolioRecoveryReview: ModelValue {
    var query: FolioRecoveryQuery = FolioRecoveryQuery()
    var entries: [FolioRecoveryEntry] = []
}

struct FolioRecoveryDecision: ModelValue {
    var query: FolioRecoveryQuery = FolioRecoveryQuery()
    var entry: FolioRecoveryEntry = FolioRecoveryEntry()
    var choice: FolioRecoveryDecision.Choice = .unspecified
    enum Choice: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case resume = 1
        case skip = 2
        init() { self = .unspecified }
    }
}

struct FolioJobItemResult: ModelValue {
    var index: UInt64 = .init()
    private var _source: FolioActionSource?
    var source: FolioActionSource {
        get { _source ?? FolioActionSource() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var state: FolioItemState = .init()
    var copyFailedAt: Date?
    var bytesDone: UInt64 = .init()
    private var _bytesTotal: UInt64?
    var bytesTotal: UInt64 {
        get { _bytesTotal ?? 0 }
        set { _bytesTotal = newValue }
    }
    var hasBytesTotal: Bool { _bytesTotal != nil }
    private var _output: FolioResource?
    var output: FolioResource {
        get { _output ?? FolioResource() }
        set { _output = newValue }
    }
    var hasOutput: Bool { _output != nil }
    private var _failure: String?
    var failure: String {
        get { _failure ?? String() }
        set { _failure = newValue }
    }
    var hasFailure: Bool { _failure != nil }
    private var _conflict: FolioJobConflict?
    var conflict: FolioJobConflict {
        get { _conflict ?? FolioJobConflict() }
        set { _conflict = newValue }
    }
    var hasConflict: Bool { _conflict != nil }
    mutating func clearConflict() { _conflict = nil }
    private var _recoveryLocation: FolioLocation?
    var recoveryLocation: FolioLocation {
        get { _recoveryLocation ?? FolioLocation() }
        set { _recoveryLocation = newValue }
    }
    var hasRecoveryLocation: Bool { _recoveryLocation != nil }
    var permissionsNotPreserved: Bool = .init()
    var archiveNamesAdjusted: Bool?
    var verifying: Bool?
}

struct FolioJobConflict: ModelValue {
    var conflictID: String = .init()
    var existing: FolioResource = FolioResource()
}

enum TransferTiming: Int, CaseIterable, Codable, Sendable {
    case deferred, preScan, pauseOnConflict
}

struct FolioConflictQuery: ModelValue {
    var instanceID: String = ""
    var jobID: String = ""
    var conflictID: String = ""
    var revision: UInt64 = 0
}

struct FolioConflictReview: ModelValue {
    var query: FolioConflictQuery = FolioConflictQuery()
    private var _source: FolioResource?
    var source: FolioResource {
        get { _source ?? FolioResource() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var available: [FolioConflictChoice] = .init()
    var suggestion: FolioConflictChoice = .init()
}

struct FolioConflictDecision: ModelValue {
    var query: FolioConflictQuery = FolioConflictQuery()
    var choice: FolioConflictChoice = .unspecified
    var scope: FolioConflictDecision.Scope = .item
    private var _name: String?
    var name: String {
        get { _name ?? String() }
        set { _name = newValue }
    }
    mutating func clearName() { _name = nil }
    enum Scope: Int, CaseIterable, Codable, Sendable {
        case item = 0
        case remaining = 1
        case saveRule = 2
        init() { self = .item }
    }
}

enum ConflictResolution: Sendable {
    case skip, keepBoth
}

struct ShellSize: ModelValue {
    var rows: UInt32 = 0
    var cols: UInt32 = 0
}

struct ShellPrompt: ModelValue {
    var prompt: UInt64 = 0
    var directory: Data = Data()
    var fromEdit: Bool = false
}
