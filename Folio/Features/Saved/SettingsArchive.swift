import Foundation

/// A portable selection of settings. No profile names, identifiers or keychain records.
struct SettingsArchive {
    private static let format = "folio-settings"
    private static let version = 1
    let values: [SettingKey: SettingValue]

    var groups: [SettingGroup] {
        SettingGroup.allCases.filter { group in values.keys.contains { $0.definition.group == group } }
    }

    static func export(_ profile: SettingsProfile, groups: Set<SettingGroup>) throws -> Data {
        guard !groups.isEmpty else { throw SettingsError.emptySelection }
        // Include defaults so importing a theme also clears conflicting overrides in that theme.
        let keys = SettingKey.allCases.filter { groups.contains($0.definition.group) }
        let values = Dictionary(uniqueKeysWithValues: keys.map { ($0, profile[$0]) })
        return try JSONSerialization.data(
            withJSONObject: ["format": format, "version": version, "values": SettingsJSON.fields(values)],
            options: [.prettyPrinted, .sortedKeys]
        )
    }

    /// Validate all fields before presenting a selection, including categories the user may skip.
    init(json: Data) throws {
        let root = try SettingsJSON.object(json)
        guard root["format"] as? String == Self.format else { throw SettingsError.invalid("format") }
        guard SettingsJSON.integer(root["version"]) == Self.version else { throw SettingsError.unsupportedVersion }
        try SettingsJSON.checkKeys(root, allowed: ["format", "version", "values"], path: "$")
        values = try SettingsJSON.readValues(root["values"], path: "values")
        guard !values.isEmpty else { throw SettingsError.invalid("values") }
    }

    func selected(_ selection: Set<SettingGroup>) throws -> [SettingKey: SettingValue] {
        guard !selection.isEmpty, selection.isSubset(of: groups) else { throw SettingsError.emptySelection }
        return values.filter { selection.contains($0.key.definition.group) }
    }
}
