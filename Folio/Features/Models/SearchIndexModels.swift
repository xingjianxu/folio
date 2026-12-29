import Foundation

struct FolioIndexSettingsSnapshot: ModelValue {
    private var _source: FolioSourceKey?
    var source: FolioSourceKey {
        get { _source ?? FolioSourceKey() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var online: Bool = false
    var paused: Bool = false
    var scopes: [FolioIndexSettingsScope] = []
    var exclusions: [FolioIndexSettingsExclusion] = []
    var policy: FolioIndexSettingsPolicy = FolioIndexSettingsPolicy()
    var sizeBytes: UInt64 = 0
    var indexedDocuments: UInt64 = 0
}

struct FolioIndexSettingsScope: ModelValue {
    var path: Data = Data()
    var level: FolioIndexSettingsLevel = .unspecified
    private var _progress: FolioIndexSettingsProgress?
    var progress: FolioIndexSettingsProgress {
        get { _progress ?? FolioIndexSettingsProgress() }
        set { _progress = newValue }
    }
    var hasProgress: Bool { _progress != nil }
    mutating func clearProgress() { _progress = nil }
}

struct FolioIndexSettingsProgress: ModelValue {
    var state: FolioIndexSettingsProgress.State = .unspecified
    var entriesIndexed: UInt64 = 0
    var entriesSkipped: UInt64 = 0
    var entriesFailed: UInt64 = 0
    enum State: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case queued = 1
        case scanning = 2
        case completed = 3
        case cancelled = 4
        case paused = 5
        case offline = 6
        case waitingForIdle = 7
        case waitingForPower = 8
        case waitingForDisk = 9
        case unavailable = 10
        init() { self = .unspecified }
    }
}

struct FolioSearchScope: ModelValue {
    private var _source: FolioSourceKey?
    var source: FolioSourceKey {
        get { _source ?? FolioSourceKey() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var includePaths: [Data] = []
    var excludePaths: [Data] = []
    var traverseUnindexed: Bool = false
}

struct FolioSearchText: ModelValue {
    var text: String = ""
    var targets: [FolioSearchText.Target] = []
    var pattern: FolioSearchText.Pattern = .unspecified
    var caseSensitive: Bool = false
    enum Target: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case name = 1
        case path = 2
        case media = 3
        case content = 4
        init() { self = .unspecified }
    }
    enum Pattern: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case fuzzy = 1
        case contains = 2
        case exact = 3
        case wildcard = 4
        case regex = 5
        init() { self = .unspecified }
    }
}
