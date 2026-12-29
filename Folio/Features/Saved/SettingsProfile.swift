import Foundation

enum SettingsError: LocalizedError, Equatable {
    case invalid(String)
    case unsupportedVersion
    case emptySelection
    case readFailed
    case changedOnDisk
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .invalid(let path): "设置字段“\(path)”无效，请检查格式或取值。"
        case .unsupportedVersion: "不支持此设置文件的 version。"
        case .emptySelection: "请选择至少一项设置。"
        case .readFailed: "无法读取设置文件。"
        case .changedOnDisk: "设置文件已更改，请重新载入后再编辑。"
        case .writeFailed: "无法保存设置，请检查文件权限和剩余空间。"
        }
    }
}

struct SettingsProfile: Identifiable, Equatable {
    let id: UUID
    let name: String
    private(set) var overrides: [SettingKey: SettingValue] = [:]

    init(id: UUID = UUID(), name: String = "默认") {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate init(id: UUID = UUID(), name: String = "默认", fields: Any?, path: String) throws {
        self.init(id: id, name: name)
        let values = try SettingsJSON.readValues(fields, path: path)
        overrides = values.filter { $0.value != $0.key.definition.defaultValue }
    }

    subscript(key: SettingKey) -> SettingValue {
        overrides[key] ?? key.definition.defaultValue
    }

    mutating func set(_ value: SettingValue, for key: SettingKey, path: String = "values") throws {
        let definition = key.definition
        guard definition.accepts(value) else { throw SettingsError.invalid("\(path).\(key.rawValue)") }
        overrides[key] = value == definition.defaultValue ? nil : value
    }
}

/// Read the whole library before publishing any profile, including the inactive ones.
/// Only paths assembled from known schema keys and array indices can reach diagnostics.
struct SettingsDocument: Equatable {
    static let version = 2
    private(set) var profiles: [SettingsProfile]
    private var activeIndex: Int
    var active: SettingsProfile { profiles[activeIndex] }

    init() {
        profiles = [SettingsProfile()]
        activeIndex = 0
    }

    mutating func select(_ id: UUID) throws {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw SettingsError.invalid("activeProfile")
        }
        activeIndex = index
    }

    mutating func append(_ profile: SettingsProfile) throws {
        let path = "profiles[\(profiles.count)]"
        guard !profiles.contains(where: { $0.id == profile.id }) else { throw SettingsError.invalid(path + ".id") }
        guard !profile.name.isEmpty, !profiles.contains(where: { $0.name.lowercased() == profile.name.lowercased() }) else {
            throw SettingsError.invalid(path + ".name")
        }
        activeIndex = profiles.count
        profiles.append(profile)
    }

    mutating func update(_ changes: [SettingKey: SettingValue]) throws {
        var profile = active
        for (key, value) in changes { try profile.set(value, for: key) }
        profiles[activeIndex] = profile
    }

    func json() throws -> Data {
        let rows = profiles.map { profile -> [String: Any] in
            ["id": profile.id.uuidString, "name": profile.name, "values": SettingsJSON.fields(profile.overrides)]
        }
        return try JSONSerialization.data(
            withJSONObject: ["version": Self.version, "activeProfile": active.id.uuidString, "profiles": rows],
            options: [.prettyPrinted, .sortedKeys]
        )
    }

    init(json: Data) throws {
        let root = try SettingsJSON.object(json)
        guard let version = SettingsJSON.integer(root["version"]) else { throw SettingsError.invalid("version") }
        profiles = []
        activeIndex = 0
        switch version {
        case 1:
            // Single-profile v1 has only version and values. Upgrade on the next explicit write.
            try SettingsJSON.checkKeys(root, allowed: ["version", "values"], path: "$")
            try append(SettingsProfile(fields: root["values"], path: "values"))
        case Self.version:
            try SettingsJSON.checkKeys(root, allowed: ["version", "profiles", "activeProfile"], path: "$")
            guard let rows = root["profiles"] as? [Any], !rows.isEmpty else { throw SettingsError.invalid("profiles") }
            for (index, row) in rows.enumerated() {
                let path = "profiles[\(index)]"
                guard let item = row as? [String: Any] else { throw SettingsError.invalid(path) }
                try SettingsJSON.checkKeys(item, allowed: ["id", "name", "values"], path: path)
                let id = try SettingsJSON.uuid(item["id"], path: path + ".id")
                guard let name = item["name"] as? String else { throw SettingsError.invalid(path + ".name") }
                try append(SettingsProfile(id: id, name: name, fields: item["values"], path: path + ".values"))
            }
            try select(SettingsJSON.uuid(root["activeProfile"], path: "activeProfile"))
        default:
            throw SettingsError.unsupportedVersion
        }
    }
}

/// Shared by the profile library, manual exports and the local edit history.
enum SettingsJSON {
    static func object(_ data: Data) throws -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError.invalid("$")
        }
        return root
    }

    static func fields(_ values: [SettingKey: SettingValue]) -> [String: Any] {
        var fields: [String: Any] = [:]
        for (key, value) in values {
            switch value {
            case .locationItems(let items): fields[key.rawValue] = items.fields
            case .contextMenus(let menus): fields[key.rawValue] = menus.fields
            case .pointerMappings(let mappings): fields[key.rawValue] = mappings.fields
            case .shortcuts(let tables): fields[key.rawValue] = tables.fields
            case .formatting(let rules): fields[key.rawValue] = rules.fields
            case .visibility(let layers): fields[key.rawValue] = layers.fields
            case .flag(let enabled): fields[key.rawValue] = enabled
            case .integer(let number): fields[key.rawValue] = number
            case .choice(let option): fields[key.rawValue] = option
            }
        }
        return fields
    }

    static func uuid(_ raw: Any?, path: String) throws -> UUID {
        guard let string = raw as? String, let id = UUID(uuidString: string) else { throw SettingsError.invalid(path) }
        return id
    }

    static func checkKeys(_ object: [String: Any], allowed: Set<String>, path: String) throws {
        if !allowed.isSuperset(of: object.keys) { throw SettingsError.invalid(path + ".<unknown>") }
    }

    static func integer(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }

    static func readValues(_ raw: Any?, path: String) throws -> [SettingKey: SettingValue] {
        var values: [SettingKey: SettingValue] = [:]
        guard var fields = raw as? [String: Any] else { throw SettingsError.invalid(path) }
        // Validate retired bar settings in old profiles, theme exports and history, then discard them.
        if let material = fields.removeValue(forKey: "appearance.material") {
            guard let id = material as? String, ["system", "thin", "thick"].contains(id) else {
                throw SettingsError.invalid(path + ".appearance.material")
            }
        }
        if let transparency = fields.removeValue(forKey: "appearance.reduceTransparency") {
            guard let flag = transparency as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                throw SettingsError.invalid(path + ".appearance.reduceTransparency")
            }
        }
        // Keep explicit profile choices when upgrading the single-space switcher setting.
        if let legacy = fields.removeValue(forKey: "layout.showSingleSpace") {
            guard let flag = legacy as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                throw SettingsError.invalid(path + ".layout.showSingleSpace")
            }
            values[.sidebarWorkspace] = .flag(flag.boolValue)
        }
        let legacyDensity = fields.removeValue(forKey: "appearance.density")
        for (name, field) in fields {
            guard let key = SettingKey(rawValue: name) else { throw SettingsError.invalid(path + ".<unknown>") }
            let value: SettingValue
            if key == .locationItems, let fields = field as? SidebarLocationSettings.Fields,
               let items = SidebarLocationSettings(fields: fields) {
                value = .locationItems(items)
            } else if key == .contextMenus, let fields = field as? [String: Any],
               let menus = ContextMenuSettings(fields: fields) {
                value = .contextMenus(menus)
            } else if key == .pointerMappings, let rows = field as? PointerMappings.Fields,
                      let mappings = PointerMappings(fields: rows) {
                value = .pointerMappings(mappings)
            } else if key == .shortcuts, let fields = field as? ShortcutOverrides.Fields,
               let tables = ShortcutOverrides(fields: fields) {
                value = .shortcuts(tables)
            } else if key == .formatting, let rows = field as? [[String: Any]], let rules = [FormattingRule](fields: rows) {
                value = .formatting(rules)
            } else if key == .visibility, let rows = field as? [[String: Any]], let layers = [VisibilityLayer](fields: rows) {
                value = .visibility(layers)
            } else if let number = field as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                value = .flag(number.boolValue)
            } else if let number = integer(field) {
                value = .integer(number)
            } else if let id = field as? String {
                value = .choice(id)
            } else {
                throw SettingsError.invalid("\(path).\(key.rawValue)")
            }
            guard key.definition.accepts(value) else { throw SettingsError.invalid("\(path).\(key.rawValue)") }
            values[key] = value
        }
        if let legacyDensity {
            // Older exports included inactive custom dimensions even for fixed presets.
            // Translate only after validating them, so a corrupt file still fails atomically.
            let list: (height: SettingValue, spacing: SettingValue)
            switch legacyDensity as? String {
            case "automatic", "compact": list = (.integer(20), .integer(4))
            case "standard": list = (.integer(28), .integer(8))
            case "comfortable": list = (.integer(36), .integer(16))
            case "custom": list = (values[.rowHeight] ?? .integer(28), values[.rowSpacing] ?? .integer(8))
            default: throw SettingsError.invalid(path + ".appearance.density")
            }
            let automatic = legacyDensity as? String == "automatic"
            values[.rowHeight] = list.height
            values[.rowSpacing] = list.spacing
            values[.sidebarRowHeight] = automatic ? .integer(28) : list.height
            values[.sidebarRowSpacing] = automatic ? .integer(8) : list.spacing
        }
        return values
    }
}
