import Foundation
import Observation

struct CopyPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var template = "{{name}} | {{size}} | {{modified}}"
    var format = CopyListFormat.lines

    func supports(_ selection: CopyAsSelection) -> Bool {
        (try? CopyTemplate(template).supports(selection)) == true
    }

    func text(in selection: CopyAsSelection) -> String? {
        guard let rows = try? CopyTemplate(template).rows(in: selection) else { return nil }
        return format.render(rows, header: name)
    }
}

/// Window-independent format data only. No selection or expanded paths are saved.
@MainActor @Observable
final class CopyPresetStore {
    static let shared = CopyPresetStore(defaults: FolioConfiguration.defaults)
    private static let key = "FolioCopyPresets"
    private let defaults: UserDefaults?
    private(set) var presets: [CopyPreset] = []

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([CopyPreset].self, from: data) {
            presets = saved
        }
    }

    func problem(_ draft: CopyPreset) -> String? {
        do { _ = try CopyTemplate(draft.template) }
        catch { return error.localizedDescription }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "请输入预设名称。" }
        if presets.contains(where: { $0.id != draft.id && $0.name == name }) { return "预设名称已存在。" }
        return nil
    }

    func save(_ draft: CopyPreset) {
        guard problem(draft) == nil else { return }
        var preset = draft
        preset.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = presets.firstIndex(where: { $0.id == draft.id }) {
            presets[index] = preset
        } else {
            presets.append(preset)
        }
        persist()
    }

    func replacePresets(with imported: [CopyPreset]) {
        presets = imported
        persist()
    }

    func remove(_ id: UUID) {
        presets.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(presets) { defaults?.set(data, forKey: Self.key) }
    }
}
