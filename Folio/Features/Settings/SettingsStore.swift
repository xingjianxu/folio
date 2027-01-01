import Foundation
import Observation

/// One observable snapshot for all windows. A rejected edit never changes it.
@MainActor @Observable
final class SettingsStore {
    static let shared = SettingsStore(url: FolioConfiguration.usesSamples
        ? nil : FolioConfiguration.dataDirectory.appending(path: "settings.json"))

    let url: URL?
    private(set) var document = SettingsDocument()
    private(set) var readError: SettingsError?
    @ObservationIgnored private var original: Data?
    @ObservationIgnored private var originalHistory: Data?
    private var history = SettingsHistory()
    private(set) var historyWarning: String?
    private(set) var itemPinCleanupWarning: String?
    private var historyURL: URL? { url?.deletingPathExtension().appendingPathExtension("history.json") }
    var changes: [SettingsChange] { history.entries.filter { $0.profileID == active.id } }

    var active: SettingsProfile { document.active }
    var profiles: [SettingsProfile] { document.profiles }

    init(url: URL?) {
        self.url = url
        do { try reload() } catch { /* reload retains the safe error for the settings view. */ }
    }

    func reload() throws(SettingsError) {
        guard let url else { return }
        itemPinCleanupWarning = nil
        do {
            if let bytes = try Self.read(url) {
                let decoded: SettingsDocument
                do { decoded = try SettingsDocument(json: bytes) }
                catch {
                    if (try? Self.containsRetiredItemPins(bytes)) == true {
                        recordItemPinCleanupFailure("无法清除配置方案中的旧置顶设置。")
                    }
                    throw error
                }
                original = bytes
                document = decoded
                do {
                    if try Self.containsRetiredItemPins(bytes) {
                        original = try Self.replaceAfterRead(url, original: bytes, with: decoded.json())
                    }
                } catch {
                    recordItemPinCleanupFailure("无法清除配置方案中的旧置顶设置。")
                }
            } else if original != nil {
                document = SettingsDocument()
                original = nil
            }
            readError = nil
            do {
                let historyBytes = try historyURL.flatMap(Self.read)
                originalHistory = historyBytes
                history = try historyBytes.map(SettingsHistory.init(json:)) ?? SettingsHistory()
                historyWarning = nil
                if let historyURL, let bytes = originalHistory {
                    do {
                        if try Self.containsRetiredItemPins(bytes) {
                            originalHistory = try Self.replaceAfterRead(historyURL, original: bytes, with: history.json())
                        }
                    } catch {
                        recordItemPinCleanupFailure("无法清除变更历史中的旧置顶设置。")
                    }
                }
            } catch {
                if let originalHistory, (try? Self.containsRetiredItemPins(originalHistory)) == true {
                    recordItemPinCleanupFailure("无法清除变更历史中的旧置顶设置。")
                }
                history = SettingsHistory()
                historyWarning = "无法读取变更历史。请修复历史文件后重新载入，期间的新记录只在本次运行中保留。"
            }
        } catch {
            let problem = error as? SettingsError ?? .readFailed
            readError = problem
            throw problem
        }
    }

    @discardableResult
    func createProfile(name: String) throws -> UUID {
        let profile = SettingsProfile(name: name)
        var next = document
        try next.append(profile)
        try commit(next)
        return profile.id
    }

    func persistProfile() throws { try commit(document) }

    func selectProfile(_ id: UUID) throws {
        var next = document
        try next.select(id)
        try commit(next)
    }

    func update(_ changes: [SettingKey: SettingValue], editing profile: SettingsProfile) throws {
        guard active == profile else { throw SettingsError.changedProfile }
        try update(changes)
    }

    func update(_ changes: [SettingKey: SettingValue]) throws {
        var next = document
        try next.update(changes)
        try commit(next)
    }

    func reset(_ group: SettingGroup) throws {
        // Reset all overrides in the category, even those hidden by a search.
        let keys = active.overrides.keys.filter { $0.definition.group == group }
        try update(Dictionary(uniqueKeysWithValues: keys.map { ($0, $0.definition.defaultValue) }))
    }

    func applyJSON(_ data: Data) throws {
        try commit(SettingsDocument(json: data))
    }

    func restore(_ changeID: UUID, keys: Set<SettingKey>) throws {
        guard let change = changes.first(where: { $0.id == changeID }),
              !keys.isEmpty, keys.isSubset(of: change.previous.keys) else { throw SettingsError.emptySelection }
        try update(change.previous.filter { keys.contains($0.key) })
    }

    func importSettings(_ archive: SettingsArchive, groups: Set<SettingGroup>, into profileID: UUID) throws {
        guard active.id == profileID else { throw SettingsError.changedOnDisk }
        try update(archive.selected(groups))
    }

    func exportSettings(_ groups: Set<SettingGroup>, to destination: URL) throws {
        try writeExport(SettingsArchive.export(active, groups: groups), to: destination)
    }

    func exportShortcuts(to destination: URL) throws {
        try writeExport(ShortcutArchive.export(active), to: destination)
    }

    private func writeExport(_ data: Data, to destination: URL) throws {
        if let readError { throw readError }
        let target = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard ![url, historyURL].compactMap({ $0?.standardizedFileURL.resolvingSymlinksInPath() }).contains(target)
        else { throw SettingsError.writeFailed }
        do { try data.write(to: destination, options: .atomic) }
        catch { throw SettingsError.writeFailed }
    }

    private static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw SettingsError.readFailed }
    }

    private func recordItemPinCleanupFailure(_ message: String) {
        itemPinCleanupWarning = [itemPinCleanupWarning, message].compactMap { $0 }.joined(separator: "\n")
    }

    private static func containsRetiredItemPins(_ data: Data) throws -> Bool {
        func contains(_ value: Any) -> Bool {
            if let object = value as? [String: Any] {
                return object["layout.sidebarPins"] != nil || object["action"] as? String == "toggleItemPin"
                    || object.values.contains(where: contains)
            }
            return (value as? [Any])?.contains(where: contains) ?? false
        }
        return contains(try SettingsJSON.object(data))
    }

    private static func replaceAfterRead(_ url: URL, original: Data, with cleaned: Data) throws -> Data {
        guard try read(url) == original else { throw SettingsError.changedOnDisk }
        try cleaned.write(to: url, options: .atomic)
        return cleaned
    }

    private func commit(_ next: SettingsDocument) throws {
        if let readError { throw readError }
        if let url {
            // Do not overwrite a file edited (or damaged) since our last successful read.
            let current = try Self.read(url)
            guard current == original else {
                if let current { _ = try SettingsDocument(json: current) }
                throw SettingsError.changedOnDisk
            }
            do {
                let data = try next.json()
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try data.write(to: url, options: .atomic)
                original = data
            } catch {
                throw SettingsError.writeFailed
            }
        }
        // Publish and log only successful writes. A damaged history must never replace or block preferences.
        let old = document
        document = next
        guard old.profiles != next.profiles, history.record(from: old, to: next),
              let historyURL, historyWarning == nil else { return }
        do {
            guard try Self.read(historyURL) == originalHistory else { throw SettingsError.changedOnDisk }
            let bytes = try history.json()
            try bytes.write(to: historyURL, options: .atomic)
            originalHistory = bytes
        } catch {
            historyWarning = "设置已保存，但无法写入变更历史。新记录只在本次运行中保留。"
        }
    }
}
