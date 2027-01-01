import Foundation

enum FolioNameOrder: Int, CaseIterable, Codable, Sendable {
    case ascending = 0
    case descending = 1
    init() { self = .ascending }
}

enum FolioBrowseError: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case accessDenied = 1
    case stale = 2
    case unsupported = 3
    case io = 4
    case invalidRequest = 5
    case staleResult = 6
    case invalidPattern = 7
    case invalidVisibility = 8
    init() { self = .unspecified }
}

enum FolioActionKind: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case createFile = 1
    case createDirectory = 2
    case rename = 3
    case copy = 4
    case move = 5
    case trash = 6
    case permanentDelete = 7
    case moveToNewDirectory = 8
    case restore = 9
    case createArchive = 10
    case addToArchive = 11
    case removeFromArchive = 12
    case renameArchiveMember = 13
    case createSymlink = 14
    case saveEdit = 15
    init() { self = .unspecified }
}

enum FolioQueuePriority: Int, CaseIterable, Codable, Sendable {
    case normal = 0
    case background = 1
    case high = 2
    case immediate = 3
    init() { self = .normal }
}

enum FolioJobState: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case queued = 1
    case running = 2
    case waiting = 3
    case succeeded = 4
    case partial = 5
    case failed = 6
    case cancelled = 7
    case interrupted = 8
    case paused = 9
    init() { self = .unspecified }
}

enum FolioJobControl: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case pause = 1
    case resume = 2
    case cancel = 3
    case retryFailed = 4
    init() { self = .unspecified }
}

enum FolioItemState: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case pending = 1
    case running = 2
    case waiting = 3
    case completed = 4
    case skipped = 5
    case failed = 6
    init() { self = .unspecified }
}

enum FolioConflictChoice: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case skip = 1
    case keepBoth = 2
    case rename = 3
    case replace = 4
    case replaceIfOlder = 5
    case replaceIfSmaller = 6
    case skipIfIdentical = 7
    case mergeDirectories = 8
    init() { self = .unspecified }
}

enum FolioMessageCategory: Int, CaseIterable, Codable, Sendable {
    case all = 0
    case conflict = 1
    case exception = 2
    case recovery = 3
    case completion = 4
    init() { self = .all }
}

enum FolioIndexSettingsLevel: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case l0 = 1
    case l1 = 2
    case l2 = 3
    case l3 = 4
    init() { self = .unspecified }
}

enum FolioSearchMatchArea: Int, CaseIterable, Codable, Sendable {
    case unspecified = 0
    case name = 1
    case path = 2
    case media = 3
    case content = 4
    case ocr = 5
    case conditions = 6
    init() { self = .unspecified }
}

struct SQLitePreviewPage: ModelValue {
    var version: Data = Data()
    var tables: [String] = []
    var columns: [SQLitePreviewPage.Column] = []
    var rows: [SQLitePreviewPage.Row] = []
    var hasNext: Bool = false
    var limited: Bool = false
    var checkpointOnly: Bool = false
    struct Column: ModelValue {
        var name: String = ""
        var declaredType: String = ""
        var notNull: Bool = false
        var primaryKey: UInt32 = 0
    }
    struct Row: ModelValue {
        var values: [String] = []
    }
}

enum ThumbnailPriority: Int, CaseIterable, Codable, Sendable {
    case visible, nearby, offscreen
}

struct ThumbnailInfo: ModelValue {
    var sizeBytes: UInt64 = 0
    var pixels: UInt32 = 0
    var version: String = ""
}

struct DirectorySizeQuery: ModelValue {
    private var _location: FolioLocation?
    var location: FolioLocation {
        get { _location ?? FolioLocation() }
        set { _location = newValue }
    }
    var hasLocation: Bool { _location != nil }
    var policy: DirectorySizeQuery.Policy = .default
    var refresh: Bool = false
    enum Policy: Int, CaseIterable, Codable, Sendable {
        case `default` = 0
        case automatic = 1
        case manual = 2
        init() { self = .`default` }
    }
}

struct FolioDirectorySize: ModelValue {
    var logicalBytes: UInt64 = 0
    var allocatedBytes: UInt64 = 0
    var fileCount: UInt64 = 0
    var directoryCount: UInt64 = 0
}

struct FlatDirectoryQuery: ModelValue {
    private var _location: FolioLocation?
    var location: FolioLocation {
        get { _location ?? FolioLocation() }
        set { _location = newValue }
    }
    var hasLocation: Bool { _location != nil }
    var mode: FlatDirectoryQuery.Mode = .files
    private var _maxDepth: UInt32?
    var maxDepth: UInt32 {
        get { _maxDepth ?? 0 }
        set { _maxDepth = newValue }
    }
    var hasMaxDepth: Bool { _maxDepth != nil }
    var excludeHidden: Bool = false
    var excludedDirectories: [Data] = []
    var fileExtensions: [String] = []
    enum Mode: Int, CaseIterable, Codable, Sendable {
        case files = 0
        case filesAndDirectories = 1
        case emptyDirectories = 2
        init() { self = .files }
    }
}

struct FolioFlatBatch: ModelValue {
    var entries: [FolioResource] = []
    var failures: [FolioEntryFailure] = []
}

struct FolioSourceKey: ModelValue {
    var instanceID: String = ""
    var sourceID: String = ""
}

struct FolioResourceID: ModelValue {
    private var _source: FolioSourceKey?
    var source: FolioSourceKey {
        get { _source ?? FolioSourceKey() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var objectID: String = ""
}

struct FolioLocation: ModelValue {
    private var _source: FolioSourceKey?
    var source: FolioSourceKey {
        get { _source ?? FolioSourceKey() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    private var _address: FolioAddress?
    var address: FolioAddress {
        get { _address ?? FolioAddress() }
        set { _address = newValue }
    }
    var hasAddress: Bool { _address != nil }
}

struct FolioAddress: ModelValue {
    var value: FolioAddress.Value? = nil
    var local: FolioLocalAddress {
        get { if case .local(let value) = value { return value }; return FolioLocalAddress() }
        set { value = .local(newValue) }
    }
    var virtual: FolioVirtualAddress {
        get { if case .virtual(let value) = value { return value }; return FolioVirtualAddress() }
        set { value = .virtual(newValue) }
    }
    var archiveMember: FolioArchiveMember {
        get { if case .archiveMember(let value) = value { return value }; return FolioArchiveMember() }
        set { value = .archiveMember(newValue) }
    }
    enum Value: Hashable, Codable, Sendable {
        case local(FolioLocalAddress)
        case virtual(FolioVirtualAddress)
        case archiveMember(FolioArchiveMember)
    }
}

struct FolioLocalAddress: ModelValue {
    var path: Data = Data()
    var kind: FolioLocalAddress.Kind = .unspecified
    enum Kind: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case file = 1
        case directory = 2
        case symlink = 3
        case other = 4
        init() { self = .unspecified }
    }
}

struct FolioVirtualAddress: ModelValue {
    var kind: FolioVirtualAddress.Kind = .unspecified
    var key: String = ""
    enum Kind: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case collection = 1
        case tag = 2
        case search = 3
        case staging = 4
        case recent = 5
        case trash = 6
        init() { self = .unspecified }
    }
}

struct FolioArchiveMember: ModelValue {
    var archiveID: String = ""
    var member: Data = Data()
}

struct FolioCapabilities: ModelValue {
    var list: Bool = false
    var read: Bool = false
    var write: Bool = false
    var addReference: Bool = false
    var delete: Bool = false
    var restore: Bool = false
    var createSymlink: Bool = false
}

struct FolioResource: ModelValue {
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
    var displayName: String = ""
    private var _capabilities: FolioCapabilities?
    var capabilities: FolioCapabilities {
        get { _capabilities ?? FolioCapabilities() }
        set { _capabilities = newValue }
    }
    var hasCapabilities: Bool { _capabilities != nil }
    private var _sizeBytes: UInt64?
    var sizeBytes: UInt64 {
        get { _sizeBytes ?? 0 }
        set { _sizeBytes = newValue }
    }
    var hasSizeBytes: Bool { _sizeBytes != nil }
    private var _modifiedUnixMillis: Int64?
    var modifiedUnixMillis: Int64 {
        get { _modifiedUnixMillis ?? 0 }
        set { _modifiedUnixMillis = newValue }
    }
    var hasModifiedUnixMillis: Bool { _modifiedUnixMillis != nil }
    var accessedUnixMillis: Int64?
    var isHidden: Bool = false

    // Only archive listings supply these values. Some solid archives do
    // not report a separate packed size for each file.
    var archivePackedBytes: UInt64?
    var archiveEncrypted: Bool?
    var archiveCompressionRatio: Double? {
        guard let archivePackedBytes, sizeBytes > 0 else { return nil }
        return Double(archivePackedBytes) / Double(sizeBytes)
    }

    // Listing reads can change the access date without invalidating a resource snapshot.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs._id == rhs._id && lhs._address == rhs._address && lhs.displayName == rhs.displayName
            && lhs._capabilities == rhs._capabilities && lhs._sizeBytes == rhs._sizeBytes
            && lhs._modifiedUnixMillis == rhs._modifiedUnixMillis && lhs.isHidden == rhs.isHidden
            && lhs.archivePackedBytes == rhs.archivePackedBytes && lhs.archiveEncrypted == rhs.archiveEncrypted
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(_id)
        hasher.combine(_address)
        hasher.combine(displayName)
        hasher.combine(_capabilities)
        hasher.combine(_sizeBytes)
        hasher.combine(_modifiedUnixMillis)
        hasher.combine(isHidden)
        hasher.combine(archivePackedBytes)
        hasher.combine(archiveEncrypted)
    }
}

struct FolioNameQuery: ModelValue {
    var text: String = ""
    var mode: FolioNameQuery.Mode = .filter
    var syntax: FolioNameQuery.Syntax = .fuzzy
    var caseSensitive: Bool = false
    var multipleTerms: Bool = false
    var skipFolders: Bool = false
    enum Mode: Int, CaseIterable, Codable, Sendable {
        case filter = 0
        case locate = 1
        init() { self = .filter }
    }
    enum Syntax: Int, CaseIterable, Codable, Sendable {
        case fuzzy = 0
        case wildcard = 1
        case regex = 2
        init() { self = .fuzzy }
    }
}

struct FolioResultWindow: ModelValue {
    var offset: Int64 = 0
    var limit: Int32 = 0
    private var _expectedVersion: UInt64?
    var expectedVersion: UInt64 {
        get { _expectedVersion ?? 0 }
        set { _expectedVersion = newValue }
    }
    var hasExpectedVersion: Bool { _expectedVersion != nil }
}

struct FolioVisibilityRule: ModelValue {
    var kind: FolioVisibilityRule.Kind = .unspecified
    var pattern: String = ""
    enum Kind: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case name = 1
        case path = 2
        case type = 3
        case wildcard = 4
        case regex = 5
        init() { self = .unspecified }
    }
}

struct FolioDirectoryVisibility: ModelValue {
    var rules: [FolioVisibilityRule] = []
    var respectGitignore: Bool = false
}

struct DirectoryPageQuery: ModelValue {
    private var _location: FolioLocation?
    var location: FolioLocation {
        get { _location ?? FolioLocation() }
        set { _location = newValue }
    }
    var hasLocation: Bool { _location != nil }
    private var _window: FolioResultWindow?
    var window: FolioResultWindow {
        get { _window ?? FolioResultWindow() }
        set { _window = newValue }
    }
    var hasWindow: Bool { _window != nil }
    var order: FolioNameOrder = .init()
    var query: FolioNameQuery = FolioNameQuery()
    var excludeHidden: Bool = .init()
    private var _visibility: FolioDirectoryVisibility?
    var visibility: FolioDirectoryVisibility {
        get { _visibility ?? FolioDirectoryVisibility() }
        set { _visibility = newValue }
    }
    var hasVisibility: Bool { _visibility != nil }
}

struct FolioEntryFailure: ModelValue {
    private var _location: FolioLocation?
    var location: FolioLocation {
        get { _location ?? FolioLocation() }
        set { _location = newValue }
    }
    var hasLocation: Bool { _location != nil }
    var error: FolioBrowseError = .unspecified
}

struct FolioHighlight: ModelValue {
    var start: UInt32 = 0
    var end: UInt32 = 0
}

struct FolioDirectoryEntry: ModelValue {
    private var _resource: FolioResource?
    var resource: FolioResource {
        get { _resource ?? FolioResource() }
        set { _resource = newValue }
    }
    var hasResource: Bool { _resource != nil }
    var highlights: [FolioHighlight] = .init()
    var matched: Bool = .init()
}

struct FolioDirectoryPage: ModelValue {
    private var _directory: FolioResource?
    var directory: FolioResource {
        get { _directory ?? FolioResource() }
        set { _directory = newValue }
    }
    var hasDirectory: Bool { _directory != nil }
    var offset: Int64 = .init()
    var total: Int64 = .init()
    var entries: [FolioDirectoryEntry] = .init()
    var failures: [FolioEntryFailure] = .init()
    private var _locatedIndex: Int64?
    var locatedIndex: Int64 {
        get { _locatedIndex ?? 0 }
        set { _locatedIndex = newValue }
    }
    var hasLocatedIndex: Bool { _locatedIndex != nil }
    private var _version: UInt64?
    var version: UInt64 {
        get { _version ?? 0 }
        set { _version = newValue }
    }
    var hasVersion: Bool { _version != nil }
    private var _eventCursor: FolioEventCursor?
    var eventCursor: FolioEventCursor {
        get { _eventCursor ?? FolioEventCursor() }
        set { _eventCursor = newValue }
    }
    var hasEventCursor: Bool { _eventCursor != nil }
    var hiddenCount: Int64 = .init()
}

struct FolioEventCursor: ModelValue {
    var streamID: Data = Data()
    private var _sequence: UInt64?
    var sequence: UInt64 {
        get { _sequence ?? 0 }
        set { _sequence = newValue }
    }
    var hasSequence: Bool { _sequence != nil }
}
