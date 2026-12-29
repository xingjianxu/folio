import Foundation

struct FolioCollectionRecord: ModelValue {
    var id: String = ""
    var name: String = ""
    private var _parentID: String?
    var parentID: String {
        get { _parentID ?? String() }
        set { _parentID = newValue }
    }
    var hasParentID: Bool { _parentID != nil }
    mutating func clearParentID() { _parentID = nil }
    private var _predicateJson: String?
    var predicateJson: String {
        get { _predicateJson ?? String() }
        set { _predicateJson = newValue }
    }
    var hasPredicateJson: Bool { _predicateJson != nil }
    mutating func clearPredicateJson() { _predicateJson = nil }
}

struct FolioCollectionEntry: ModelValue {
    var folioID: String = .init()
    var name: String = .init()
    private var _resource: FolioResource?
    var resource: FolioResource {
        get { _resource ?? FolioResource() }
        set { _resource = newValue }
    }
    var hasResource: Bool { _resource != nil }
    mutating func clearResource() { _resource = nil }
    var origin: FolioCollectionEntry.Origin = .init()
    var pinned: Bool = .init()
    enum Origin: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case manual = 1
        case dynamic = 2
        case both = 3
        init() { self = .unspecified }
    }
}

struct CollectionContents: ModelValue {
    var collection: FolioCollectionRecord = FolioCollectionRecord()
    var members: [FolioCollectionEntry] = []
    var exclusions: [FolioCollectionEntry] = []
}

enum CollectionEdit: Hashable, Codable, Sendable {
    case create(CollectionEdit.Create)
    case rename(String)
    case rule(CollectionEdit.Rule)
    case add(CollectionEdit.References)
    case member(CollectionEdit.MemberChange)
    case move(CollectionEdit.Parent)
    case delete(Bool)
    case createWithReferences(CollectionEdit.CreateWithReferences)
    struct Create: ModelValue {
        var name: String = ""
        private var _parentID: String?
        var parentID: String {
          get { _parentID ?? String() }
          set { _parentID = newValue }
        }
        var hasParentID: Bool { _parentID != nil }
        mutating func clearParentID() { _parentID = nil }
        private var _workspaceID: String?
        var workspaceID: String {
          get { _workspaceID ?? String() }
          set { _workspaceID = newValue }
        }
        var hasWorkspaceID: Bool { _workspaceID != nil }
        private var _predicateJson: String?
        var predicateJson: String {
          get { _predicateJson ?? String() }
          set { _predicateJson = newValue }
        }
        var hasPredicateJson: Bool { _predicateJson != nil }
        mutating func clearPredicateJson() { _predicateJson = nil }
    }
    struct Rule: ModelValue {
        private var _predicateJson: String?
        var predicateJson: String {
          get { _predicateJson ?? String() }
          set { _predicateJson = newValue }
        }
        var hasPredicateJson: Bool { _predicateJson != nil }
        mutating func clearPredicateJson() { _predicateJson = nil }
    }
    struct References: ModelValue {
        var files: [FolioActionSource] = []
    }
    struct CreateWithReferences: ModelValue {
        var collection: CollectionEdit.Create = CollectionEdit.Create()
        var files: [FolioActionSource] = []
    }
    struct MemberChange: ModelValue {
        var folioID: String = ""
        var action: CollectionEdit.MemberChange.Action = .unspecified
        enum Action: Int, CaseIterable, Codable, Sendable {
          case unspecified = 0
          case remove = 1
          case restore = 2
          case pin = 3
          case unpin = 4
          init() { self = .unspecified }
        }
    }
    struct Parent: ModelValue {
        private var _id: String?
        var id: String {
          get { _id ?? String() }
          set { _id = newValue }
        }
        var hasID: Bool { _id != nil }
    }
}

struct FolioInspectorRelationTarget: ModelValue {
    var key: String = .init()
    var name: String = .init()
    private var _resource: FolioResource?
    var resource: FolioResource {
        get { _resource ?? FolioResource() }
        set { _resource = newValue }
    }
    var hasResource: Bool { _resource != nil }
    mutating func clearResource() { _resource = nil }
}

struct FolioInspectorRelationBacklink: ModelValue {
    private var _source: FolioInspectorRelationTarget?
    var source: FolioInspectorRelationTarget {
        get { _source ?? FolioInspectorRelationTarget() }
        set { _source = newValue }
    }
    var hasSource: Bool { _source != nil }
    var scope: AttributeScope = .global
    var fieldLabel: String = ""
}

struct FolioInspectorRelationSnapshot: ModelValue {
    var targets: [FolioInspectorRelationTarget] = []
    var backlinks: [FolioInspectorRelationBacklink] = []
    var hasMoreBacklinks: Bool = false
}

struct FolioRestoreBackupCategoryResult: ModelValue {
    var category: LibraryBackupCategory = .identities
    var inserted: UInt64 = 0
    var unchanged: UInt64 = 0
    var skipped: UInt64 = 0
}

struct FolioRestoreBackupIssue: ModelValue {
    var kind: FolioRestoreBackupIssue.Kind = .unspecified
    var table: String = ""
    var recordID: String = ""
    var referenceID: String = ""
    enum Kind: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case pendingIdentity = 1
        case missingReference = 2
        case existingConflict = 3
        case unverifiedSource = 4
        init() { self = .unspecified }
    }
}

struct BackupRestoreReport: ModelValue {
    var sourceInstanceID: String = ""
    var targetInstanceID: String = ""
    var createdMs: UInt64 = 0
    var categories: [FolioRestoreBackupCategoryResult] = []
    var issueCount: UInt64 = 0
    var issues: [FolioRestoreBackupIssue] = []
    var previewDigest: String = ""
    var applied: Bool = false
}

struct FolioInspectorFormulaResult: ModelValue {
    var attributeID: String = ""
    var output: FolioInspectorFormulaResult.Output? = nil
    var value: Double {
        get { if case .value(let value) = output { return value }; return 0 }
        set { output = .value(newValue) }
    }
    var error: FolioInspectorFormulaResult.Error {
        get { if case .error(let value) = output { return value }; return .unspecified }
        set { output = .error(newValue) }
    }
    enum Output: Hashable, Codable, Sendable {
        case value(Double)
        case error(FolioInspectorFormulaResult.Error)
    }
    enum Error: Int, CaseIterable, Codable, Sendable {
        case unspecified = 0
        case invalidExpression = 1
        case unknownField = 2
        case invalidType = 3
        case divisionByZero = 4
        case cycle = 5
        case unavailableTarget = 6
        case limitExceeded = 7
        case nonfinite = 8
        case missingValue = 9
        init() { self = .unspecified }
    }
}
