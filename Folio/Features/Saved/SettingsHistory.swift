import Foundation

/// A revision contains just the values replaced in a single commit, including implicit defaults.
struct SettingsChange: Identifiable {
    let id: UUID
    let profileID: UUID
    let date: Date
    let previous: [SettingKey: SettingValue]
}

struct SettingsHistory {
    static let limit = 50
    private(set) var entries: [SettingsChange] = []

    init() {}

    mutating func record(from old: SettingsDocument, to new: SettingsDocument) -> Bool {
        let count = entries.count
        let previous = Dictionary(uniqueKeysWithValues: old.profiles.map { ($0.id, $0) })
        let remaining = Set(new.profiles.map(\.id))
        entries.removeAll { !remaining.contains($0.profileID) }
        var changed = entries.count != count
        for profile in new.profiles {
            guard let before = previous[profile.id], before.overrides != profile.overrides else { continue }
            let keys = SettingKey.allCases.filter { before[$0] != profile[$0] }
            let values = Dictionary(uniqueKeysWithValues: keys.map { ($0, before[$0]) })
            let change = SettingsChange(id: UUID(), profileID: profile.id, date: Date(), previous: values)
            entries.insert(change, at: 0)
            changed = true
            if let last = entries.lastIndex(where: { $0.profileID == profile.id }),
               entries.count(where: { $0.profileID == profile.id }) > Self.limit {
                entries.remove(at: last)
            }
        }
        return changed
    }

    func json() throws -> Data {
        let rows = entries.map { entry -> [String: Any] in
            ["id": entry.id.uuidString, "profile": entry.profileID.uuidString,
             "milliseconds": Int(entry.date.timeIntervalSince1970 * 1000),
             "previous": SettingsJSON.fields(entry.previous)]
        }
        return try JSONSerialization.data(withJSONObject: ["version": 1, "entries": rows], options: [.sortedKeys])
    }

    init(json: Data) throws {
        let root = try SettingsJSON.object(json)
        guard SettingsJSON.integer(root["version"]) == 1 else { throw SettingsError.unsupportedVersion }
        try SettingsJSON.checkKeys(root, allowed: ["version", "entries"], path: "$")
        guard let rows = root["entries"] as? [[String: Any]] else { throw SettingsError.invalid("entries") }
        var ids: Set<UUID> = []
        var counts: [UUID: Int] = [:]
        for row in rows {
            try SettingsJSON.checkKeys(row, allowed: ["id", "profile", "milliseconds", "previous"], path: "entries")
            let id = try SettingsJSON.uuid(row["id"], path: "entries.id")
            let profile = try SettingsJSON.uuid(row["profile"], path: "entries.profile")
            counts[profile, default: 0] += 1
            guard ids.insert(id).inserted, counts[profile, default: 0] <= Self.limit,
                  let previous = row["previous"] as? [String: Any], !previous.isEmpty,
                  let milliseconds = SettingsJSON.integer(row["milliseconds"]), (0...253402300799999).contains(milliseconds)
            else { throw SettingsError.invalid("entries") }
            let values = try SettingsJSON.readValues(previous, path: "entries.previous")
            // A valid edit may have changed only retired settings.
            if values.isEmpty { continue }
            let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            entries.append(SettingsChange(id: id, profileID: profile, date: date, previous: values))
        }
    }
}
