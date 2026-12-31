import Foundation
import Observation

/// Keep the original resource identity. A replacement at the same path is
/// never silently adopted. The template store reads or copies the actual bytes.
struct StaticTemplate: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let source: SavedResource

    init?(_ item: BrowserItem) {
        guard let resource = item.resource, resource.capabilities.read,
              resource.address.local.kind == .file ||
                (resource.address.local.kind == .directory && resource.capabilities.list),
              let source = try? SavedResource(resource) else { return nil }
        id = UUID()
        name = item.name
        self.source = source
    }

    var path: String { String(decoding: source.location.address.local.path, as: UTF8.self) }

    func supports(_ command: BrowserNameCommand, in location: BrowserLocation) -> Bool {
        guard let target = location.fileLocation,
              target.source.instanceID.utf8.elementsEqual(source.location.source.instanceID.utf8) else {
            return false
        }
        switch command {
        case .newFile: return source.location.address.local.kind == .file
        case .newFolder: return source.location.address.local.kind == .directory
        case .rename, .newClipboardFile: return false
        }
    }
}

@MainActor @Observable
final class StaticTemplateStore {
    static let shared = StaticTemplateStore(defaults: FolioConfiguration.defaults)
    private static let key = "FolioStaticTemplates"
    private let defaults: UserDefaults?
    private(set) var templates: [StaticTemplate] = []

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([StaticTemplate].self, from: data) {
            templates = saved
        }
    }

    func save(_ template: StaticTemplate) {
        guard !templates.contains(where: { $0.source == template.source }) else { return }
        // Explicitly saving the replacement retires a stale reference at
        // this exact location. Never choose between two identical paths.
        templates.removeAll { $0.source.location == template.source.location }
        templates.append(template)
        persist()
    }

    func replaceTemplates(with imported: [StaticTemplate]) {
        templates = imported
        persist()
    }

    func remove(_ template: StaticTemplate) {
        templates.removeAll { $0.id == template.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(templates) { defaults?.set(data, forKey: Self.key) }
    }
}
