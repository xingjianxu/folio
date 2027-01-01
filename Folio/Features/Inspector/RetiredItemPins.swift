import Foundation

extension FileInformation {
    /// The former directory store contains only retired data. Validate the
    /// legacy shape before removing it, including files with old row positions.
    func removeRetiredDirectoryPins() throws {
        struct LegacyStore: Decodable {
            struct Directory: Decodable {
                struct Entry: Decodable {
                    var isPinned: Bool
                }
                var entries: [String: Entry]
            }
            var version: Int
            var scopes: [String: Directory]
        }

        let url = root.appending(path: "manual-order.json")
        let original: Data
        do { original = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return }
        guard try JSONDecoder().decode(LegacyStore.self, from: original).version == 1 else {
            throw InformationError.invalid
        }
        guard try Data(contentsOf: url) == original else { throw InformationError.stale }
        try FileManager.default.removeItem(at: url)
    }

    func retireItemPins() -> [String] {
        var failures: [String] = []
        do { try removeRetiredDirectoryPins() }
        catch { failures.append("目录置顶：\(error.localizedDescription)") }
        do { try open() }
        catch { failures.append("集合资料库：\(error.localizedDescription)") }
        return failures
    }
}
