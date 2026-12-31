import Foundation

enum ArchiveFormat: String, Codable, CaseIterable, Sendable {
    case zip, seven = "7z", tar, gzip = "tar.gz", bzip2 = "tar.bz2", xz = "tar.xz"

    var title: String { self == .seven ? rawValue : rawValue.uppercased() }
    var supportsEncryption: Bool { self == .zip || self == .seven }
    var methods: [String] {
        switch self {
        case .zip: ["Deflate", "BZip2", "LZMA"]
        case .seven: ["LZMA2", "LZMA", "BZip2"]
        case .tar: []
        case .gzip: ["Deflate"]
        case .bzip2: ["BZip2"]
        case .xz: ["LZMA2"]
        }
    }
}

struct FolioArchiveOptions: ModelValue {
    // Optional backing keeps old queued ZIP actions decodable.
    private var _format: ArchiveFormat?
    var format: ArchiveFormat {
        get { _format ?? .zip }
        set { _format = newValue }
    }
    var method: String?
    var hideNames: Bool?
    var quickZIP: Bool?
    private var _level: UInt32?
    var level: UInt32 {
        get { _level ?? 0 }
        set { _level = newValue }
    }
    var hasLevel: Bool { _level != nil }
    var perDirectory: Bool = false
    var encrypted: Bool = false
    var volumeBytes: UInt64 = 0
}

struct FolioArchiveInspection: ModelValue {
    var member: FolioResource = FolioResource()
    var format: String = .init()
    var encoding: String = .init()
    var encodingChoice: ArchiveEncoding?
    private var _compressionRatio: Double?
    var compressionRatio: Double {
        get { _compressionRatio ?? 0 }
        set { _compressionRatio = newValue }
    }
    var hasCompressionRatio: Bool { _compressionRatio != nil }
    var requiresPassword: Bool = .init()
    var content: Data = Data()
}

struct FolioActionSource: ModelValue {
    private var _id: FolioResourceID?
    var id: FolioResourceID {
        get { _id ?? FolioResourceID() }
        set { _id = newValue }
    }
    var hasID: Bool { _id != nil }
    private var _address: FolioAddress?
    var address: FolioAddress {
        get { _address ?? FolioAddress() }
        set { _address = newValue }
    }
    var hasAddress: Bool { _address != nil }
}

struct FolioResultSelection: ModelValue {
    var version: UInt64 = 0
    private var _directoryID: FolioResourceID?
    var directoryID: FolioResourceID {
        get { _directoryID ?? FolioResourceID() }
        set { _directoryID = newValue }
    }
    var hasDirectoryID: Bool { _directoryID != nil }
    var total: Int64 = 0
    var excludedRows: [Int64] = []
}

struct FileActionPlan: ModelValue {
    var instanceID: String = .init()
    var requestID: String = .init()
    var kind: FolioActionKind = .init()
    var sources: [FolioActionSource] = .init()
    private var _destination: FolioLocation?
    var destination: FolioLocation {
        get { _destination ?? FolioLocation() }
        set { _destination = newValue }
    }
    var hasDestination: Bool { _destination != nil }
    private var _name: String?
    var name: String {
        get { _name ?? String() }
        set { _name = newValue }
    }
    var hasName: Bool { _name != nil }
    mutating func clearName() { _name = nil }
    var relativePaths: [String] = .init()
    private var _initialContent: Data?
    var initialContent: Data {
        get { _initialContent ?? Data() }
        set { _initialContent = newValue }
    }
    var hasInitialContent: Bool { _initialContent != nil }
    mutating func clearInitialContent() { _initialContent = nil }
    private var _archiveOptions: FolioArchiveOptions?
    var archiveOptions: FolioArchiveOptions {
        get { _archiveOptions ?? FolioArchiveOptions() }
        set { _archiveOptions = newValue }
    }
    var hasArchiveOptions: Bool { _archiveOptions != nil }
    private var _resultSelection: FolioResultSelection?
    var resultSelection: FolioResultSelection {
        get { _resultSelection ?? FolioResultSelection() }
        set { _resultSelection = newValue }
    }
    var hasResultSelection: Bool { _resultSelection != nil }
    mutating func clearResultSelection() { _resultSelection = nil }
}

struct FolioQueueChange: ModelValue {
    var instanceID: String = ""
    var version: UInt64 = 0
    var jobID: String = ""
    var edit: FolioQueueChange.Edit? = nil
    var parallelism: UInt32 {
        get { if case .parallelism(let value) = edit { return value }; return 0 }
        set { edit = .parallelism(newValue) }
    }
    var manual: Bool {
        get { if case .manual(let value) = edit { return value }; return false }
        set { edit = .manual(newValue) }
    }
    var globalLimit: UInt64 {
        get { if case .globalLimit(let value) = edit { return value }; return 0 }
        set { edit = .globalLimit(newValue) }
    }
    var priority: FolioQueuePriority {
        get { if case .priority(let value) = edit { return value }; return .normal }
        set { edit = .priority(newValue) }
    }
    var swap: String {
        get { if case .swap(let value) = edit { return value }; return String() }
        set { edit = .swap(newValue) }
    }
    var jobLimit: UInt64 {
        get { if case .jobLimit(let value) = edit { return value }; return 0 }
        set { edit = .jobLimit(newValue) }
    }
    enum Edit: Hashable, Codable, Sendable {
        case parallelism(UInt32)
        case manual(Bool)
        case globalLimit(UInt64)
        case priority(FolioQueuePriority)
        case swap(String)
        case jobLimit(UInt64)
    }
}

struct FolioQueueSnapshot: ModelValue {
    var instanceID: String = ""
    var version: UInt64 = 0
    var parallelism: UInt32 = 0
    var manual: Bool = false
    var globalLimit: UInt64 = 0
    var entries: [FolioQueueEntry] = []
}

struct FolioQueueEntry: ModelValue {
    var jobID: String = ""
    var priority: FolioQueuePriority = .normal
    var phase: FolioQueueEntry.Phase = .preparing
    var blockerID: String = ""
    var jobLimit: UInt64 = 0
    var bytesDone: UInt64 = 0
    var activeMicros: UInt64 = 0
    private var _remainingSeconds: UInt64?
    var remainingSeconds: UInt64 {
        get { _remainingSeconds ?? 0 }
        set { _remainingSeconds = newValue }
    }
    var hasRemainingSeconds: Bool { _remainingSeconds != nil }
    private var _remainingBytes: UInt64?
    var remainingBytes: UInt64 {
        get { _remainingBytes ?? 0 }
        set { _remainingBytes = newValue }
    }
    var hasRemainingBytes: Bool { _remainingBytes != nil }
    private var _availableBytes: UInt64?
    var availableBytes: UInt64 {
        get { _availableBytes ?? 0 }
        set { _availableBytes = newValue }
    }
    var hasAvailableBytes: Bool { _availableBytes != nil }
    enum Phase: Int, CaseIterable, Codable, Sendable {
        case preparing = 0
        case executing = 1
        case manual = 2
        case capacity = 3
        case device = 4
        case network = 5
        case locked = 6
        init() { self = .preparing }
    }
}

struct FolioJobSummary: ModelValue {
    var instanceID: String = ""
    var requestID: String = ""
    var jobID: String = ""
    var kind: FolioActionKind = .unspecified
    var state: FolioJobState = .unspecified
    var revision: UInt64 = 0
    var bytesDone: UInt64 = 0
    private var _bytesTotal: UInt64?
    var bytesTotal: UInt64 {
        get { _bytesTotal ?? 0 }
        set { _bytesTotal = newValue }
    }
    var hasBytesTotal: Bool { _bytesTotal != nil }
    mutating func clearBytesTotal() { _bytesTotal = nil }
    var selectedCount: UInt64 = 0
    private var _historyStep: FolioHistoryStep?
    var historyStep: FolioHistoryStep {
        get { _historyStep ?? FolioHistoryStep() }
        set { _historyStep = newValue }
    }
    var hasHistoryStep: Bool { _historyStep != nil }
}
