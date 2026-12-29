import Foundation

struct FolioSearchRequest: ModelValue {
    var scope: FolioSearchScope = FolioSearchScope()
    var text: FolioSearchText = FolioSearchText()
    var predicateJson: String = ""
    var limit: UInt32 = 0
    var batchSize: UInt32 = 0
}

struct FolioSearchHighlight: ModelValue {
    var byteStart: UInt32 = 0
    var byteEnd: UInt32 = 0
}

struct FolioSearchSnippet: ModelValue {
    var text: String = ""
    var highlights: [FolioSearchHighlight] = []
    var prefixEllipsis: Bool = false
    var suffixEllipsis: Bool = false
    var lineStart: UInt32 = 0
    private var _page: UInt32?
    var page: UInt32 {
        get { _page ?? 0 }
        set { _page = newValue }
    }
    var hasPage: Bool { _page != nil }
    private var _paragraph: UInt32?
    var paragraph: UInt32 {
        get { _paragraph ?? 0 }
        set { _paragraph = newValue }
    }
    var hasParagraph: Bool { _paragraph != nil }
    private var _segmentLabel: String?
    var segmentLabel: String {
        get { _segmentLabel ?? String() }
        set { _segmentLabel = newValue }
    }
    var hasSegmentLabel: Bool { _segmentLabel != nil }
    var fromOcr: Bool = false
}

struct FolioSearchResult: ModelValue {
    private var _resource: FolioResource?
    var resource: FolioResource {
        get { _resource ?? FolioResource() }
        set { _resource = newValue }
    }
    var hasResource: Bool { _resource != nil }
    mutating func clearResource() { _resource = nil }
    private var _folioID: String?
    var folioID: String {
        get { _folioID ?? String() }
        set { _folioID = newValue }
    }
    var hasFolioID: Bool { _folioID != nil }
    var origin: FolioSearchResult.Origin = .init()
    var indexLevel: UInt32 = .init()
    var matchAreas: [FolioSearchMatchArea] = .init()
    var snippets: [FolioSearchSnippet] = .init()
    enum Origin: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case index = 1
        case traversal = 2
        init() { self = .unspecified }
    }
}

struct FolioSearchBatch: ModelValue {
    private var _source: FolioSourceKey?
    var source: FolioSourceKey {
        get { _source ?? FolioSourceKey() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var results: [FolioSearchResult] = []
    var examined: UInt64 = 0
    var finished: Bool = false
    var limitReached: Bool = false
    var traversing: Bool = false
    var traversalExamined: UInt64 = 0
    var traversalFailed: UInt64 = 0
}

struct FolioCopyInheritancePolicy: ModelValue {
    var tags: Bool = false
    var rating: Bool = false
    var notes: Bool = false
    var globalAttributes: Bool = false
}

struct FolioCopyInheritanceSettings: ModelValue {
    var instanceID: String = ""
    var policy: FolioCopyInheritancePolicy = FolioCopyInheritancePolicy()
}

enum CopyInheritancePreference: Hashable, Codable, Sendable {
    case tags(Bool)
    case rating(Bool)
    case notes(Bool)
    case globalAttributes(Bool)
}
