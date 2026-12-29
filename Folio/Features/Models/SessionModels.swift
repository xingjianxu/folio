import Foundation

struct MessageQuery: ModelValue {
    var instanceID: String = ""
    var category: FolioMessageCategory = .all
    var unreadOnly: Bool = false
    private var _beforeID: Int64?
    var beforeID: Int64 {
        get { _beforeID ?? 0 }
        set { _beforeID = newValue }
    }
    var hasBeforeID: Bool { _beforeID != nil }
}

struct FolioJobMessage: ModelValue {
    var id: Int64 = .init()
    var category: FolioMessageCategory = .init()
    var job: FolioJobSummary = FolioJobSummary()
    var reason: String = ""
    var createdMs: Int64 = .init()
    private var _elapsedMs: UInt64?
    var elapsedMs: UInt64 {
        get { _elapsedMs ?? 0 }
        set { _elapsedMs = newValue }
    }
    var hasElapsedMs: Bool { _elapsedMs != nil }
    var isRead: Bool = .init()
}

struct FolioMessagePage: ModelValue {
    var messages: [FolioJobMessage] = []
    var unreadCount: UInt64 = 0
    var hasMore: Bool = false
}

struct MessageEdit: ModelValue {
    var instanceID: String = ""
    var operation: MessageEdit.Operation = .unspecified
    var scope: MessageEdit.Scope? = nil
    var messageID: Int64 {
        get { if case .messageID(let value) = scope { return value }; return 0 }
        set { scope = .messageID(newValue) }
    }
    var throughID: Int64 {
        get { if case .throughID(let value) = scope { return value }; return 0 }
        set { scope = .throughID(newValue) }
    }
    var category: FolioMessageCategory = .all
    enum Scope: Hashable, Codable, Sendable {
        case messageID(Int64)
        case throughID(Int64)
    }
    enum Operation: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case markRead = 1
        case markUnread = 2
        case clear = 3
        init() { self = .unspecified }
    }
}

struct PendingRelinks: ModelValue {
    var records: [FolioPendingRelinkRecord] = []
    private var _nextAfterFolioID: String?
    var nextAfterFolioID: String {
        get { _nextAfterFolioID ?? String() }
        set { _nextAfterFolioID = newValue }
    }
    var hasNextAfterFolioID: Bool { _nextAfterFolioID != nil }
}

struct FolioPendingRelinkRecord: ModelValue {
    var folioID: String = ""
    var lastLocation: FolioLocation = FolioLocation()
    var hints: FolioRelinkHints = FolioRelinkHints()
    var updatedMs: Int64 = 0
}

struct FolioRelinkHints: ModelValue {
    private var _sizeBytes: UInt64?
    var sizeBytes: UInt64 {
        get { _sizeBytes ?? 0 }
        set { _sizeBytes = newValue }
    }
    var hasSizeBytes: Bool { _sizeBytes != nil }
    private var _modifiedNs: Int64?
    var modifiedNs: Int64 {
        get { _modifiedNs ?? 0 }
        set { _modifiedNs = newValue }
    }
    var hasModifiedNs: Bool { _modifiedNs != nil }
    private var _contentSha256: Data?
    var contentSha256: Data {
        get { _contentSha256 ?? Data() }
        set { _contentSha256 = newValue }
    }
    var hasContentSha256: Bool { _contentSha256 != nil }
}

struct FolioRelinkCandidate: ModelValue {
    private var _resource: FolioResource?
    var resource: FolioResource {
        get { _resource ?? FolioResource() }
        set { _resource = newValue }
    }
    var hasResource: Bool { _resource != nil }
    mutating func clearResource() { _resource = nil }
    var hints: FolioRelinkHints = FolioRelinkHints()
    var changedSeconds: Int64 = 0
    var changedNanoseconds: Int64 = 0
}

struct FolioTagRuleTarget: ModelValue {
    var tagID: String = ""
    var path: String = ""
    var usageCount: UInt64 = 0
}

struct FolioTagRuleRequest: ModelValue {
    var instanceID: String = ""
    var enabled: Bool = false
    var tagID: String = ""
    var matchKind: FolioTagRuleRequest.MatchKind = .unspecified
    var matchText: String = ""
    var files: [FolioActionSource] = []
    enum MatchKind: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case nameContains = 1
        case extensionEquals = 2
        init() { self = .unspecified }
    }
}

struct FolioTagRuleMatch: ModelValue {
    private var _id: FolioResourceID?
    var id: FolioResourceID {
        get { _id ?? FolioResourceID() }
        set { _id = newValue }
    }
    var hasID: Bool { _id != nil }
    var displayName: String = ""
    var alreadyTagged: Bool = false
}

struct FolioTagRulePreview: ModelValue {
    var matches: [FolioTagRuleMatch] = []
}

struct TagRuleResult: ModelValue {
    var changedAssignments: UInt64 = 0
    var unchangedAssignments: UInt64 = 0
}
