import Foundation

enum IndexSettingsEdit: Hashable, Codable, Sendable {
    case setScope(FolioIndexSettingsSetScope)
    case removeScope(FolioIndexSettingsRemoveScope)
    case addExclusion(FolioIndexSettingsExclusion)
    case removeExclusion(FolioIndexSettingsExclusion)
    case paused(Bool)
    case rebuild
    case cancelScope(FolioIndexSettingsPath)
    case policy(FolioIndexSettingsPolicy)
}

struct FolioIndexSettingsSetScope: ModelValue {
    var path: Data = Data()
    var level: FolioIndexSettingsLevel = .unspecified
    var confirmedContent: Bool = false
}

struct FolioIndexSettingsRemoveScope: ModelValue {
    var path: Data = Data()
    var confirmedContent: Bool = false
}

struct FolioIndexSettingsPath: ModelValue {
    var path: Data = Data()
}

struct FolioIndexSettingsExclusion: ModelValue {
    private var _scopePath: Data?
    var scopePath: Data {
        get { _scopePath ?? Data() }
        set { _scopePath = newValue }
    }
    var hasScopePath: Bool { _scopePath != nil }
    var rule: FolioIndexSettingsExclusion.Rule? = nil
    var path: Data {
        get { if case .path(let value) = rule { return value }; return Data() }
        set { rule = .path(newValue) }
    }
    var name: Data {
        get { if case .name(let value) = rule { return value }; return Data() }
        set { rule = .name(newValue) }
    }
    enum Rule: Hashable, Codable, Sendable {
        case path(Data)
        case name(Data)
    }
}

struct FolioIndexSettingsPolicy: ModelValue {
    private var _idleSeconds: UInt64?
    var idleSeconds: UInt64 {
        get { _idleSeconds ?? 0 }
        set { _idleSeconds = newValue }
    }
    var hasIdleSeconds: Bool { _idleSeconds != nil }
    mutating func clearIdleSeconds() { _idleSeconds = nil }
    var externalPowerOnly: Bool = false
    var writerThreads: UInt32 = 0
    var writerMemoryBytes: UInt64 = 0
    var cpuPercent: UInt32 = 0
    private var _diskBytes: UInt64?
    var diskBytes: UInt64 {
        get { _diskBytes ?? 0 }
        set { _diskBytes = newValue }
    }
    var hasDiskBytes: Bool { _diskBytes != nil }
    mutating func clearDiskBytes() { _diskBytes = nil }
}
