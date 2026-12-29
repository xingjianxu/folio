import Foundation
import Observation

enum DirectoryContent: String, CaseIterable, Codable {
    case images, documents, media, project

    var title: String {
        switch self {
        case .images: "图片"
        case .documents: "文档"
        case .media: "媒体"
        case .project: "项目"
        }
    }

    // All presets use the existing list. Name is always visible.
    var columns: Set<FileViewColumn> {
        switch self {
        case .images: [.size, .modified]
        case .documents: [.modified]
        case .media: [.kind, .size]
        case .project: [.kind, .modified]
        }
    }

    /// Inspect only the opening snapshot. Never open files, fetch more pages
    /// or let scrolling and filter edits change a directory's classification.
    static func identify(in items: [BrowserItem]) -> Self? {
        var files = 0
        var counts: [Self: Int] = [:]
        for item in items.prefix(256) where !item.isHidden {
            let name = item.name.lowercased()
            let suffix = (name as NSString).pathExtension
            if ["package.swift", "cargo.toml", "package.json", "pyproject.toml", "go.mod",
                "cmakelists.txt", "pom.xml"].contains(name) || ["xcodeproj", "xcworkspace"].contains(suffix) {
                return .project
            }
            guard item.kind == .file else { continue }
            files += 1
            switch suffix {
            case "jpg", "jpeg", "heic", "heif", "png", "gif", "tif", "tiff", "webp", "svg", "avif", "dng", "raw", "bmp":
                counts[.images, default: 0] += 1
            case "txt", "md", "pdf", "pages", "numbers", "key", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "rtf", "csv":
                counts[.documents, default: 0] += 1
            case "mp4", "mov", "m4v", "mkv", "webm", "avi", "mp3", "m4a", "flac", "wav", "aiff", "aac", "ogg":
                counts[.media, default: 0] += 1
            case "swift", "rs", "py", "c", "cpp", "h", "java", "js", "ts", "go", "rb":
                counts[.project, default: 0] += 1
            default: break
            }
        }
        return counts.first { $0.value > files / 2 }?.key
    }
}

@MainActor @Observable
final class ViewAdaptationSettings {
    static let shared = ViewAdaptationSettings(defaults: FolioConfiguration.defaults)
    private static let key = "FolioViewAdaptation.v1"

    enum Choice: Hashable, Codable {
        case preset(DirectoryContent)
        case template(UUID)
        case grid, compact
    }

    struct Preferences: Equatable, Codable {
        var enabled = false
        var directories: [BrowserLocation: Bool] = [:]
        var choices: [DirectoryContent: Choice] = [:]

        func isEnabled(for directory: BrowserLocation) -> Bool {
            directories[directory] ?? enabled
        }

        func choice(for content: DirectoryContent) -> Choice {
            choices[content] ?? .preset(content)
        }
    }

    private let defaults: UserDefaults?
    private(set) var preferences = Preferences()
    private(set) var isReadable = true

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey: Self.key) else { return }
        do {
            preferences = try JSONDecoder().decode(Preferences.self, from: data)
        } catch {
            isReadable = false
        }
    }

    func save(_ next: Preferences) throws {
        guard isReadable else { throw CocoaError(.fileReadCorruptFile) }
        if let defaults {
            defaults.set(try JSONEncoder().encode(next), forKey: Self.key)
        }
        preferences = next
    }

    func resolve(
        directory: BrowserLocation, content: DirectoryContent?,
        templates: ViewTemplateStore, global: FileViewConfiguration
    ) -> FileViewConfiguration {
        var fallback = global
        var automaticID: UUID?
        if preferences.isEnabled(for: directory), let content {
            switch preferences.choice(for: content) {
            case .preset(let preset): fallback.columns = preset.columns
            case .template(let id): automaticID = id
            case .grid: fallback.kind = .grid
            case .compact: fallback.kind = .compact
            }
        }
        return templates.resolvedView(for: directory, automaticTemplateID: automaticID, global: fallback)
    }
}
