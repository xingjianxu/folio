#if os(macOS)
import Foundation

enum ConfigurationBackupCategory: String, CaseIterable {
    case windows, spaces, layouts, views, copyPresets, templates

    var title: String {
        switch self {
        case .windows: "窗口行为"
        case .spaces: "空间与快捷键"
        case .layouts: "布局预设"
        case .views: "目录大小偏好"
        case .copyPresets: "复制格式预设"
        case .templates: "静态模板引用"
        }
    }
}

/// The file format includes only concrete application configuration values.
struct ConfigurationBackup: Codable {
    static let format = "folio-native-configuration"
    static let version = 1

    struct Spaces: Codable {
        let configurations: [SpaceConfiguration]
        let showsSingleSpace: Bool
    }

    let format: String
    let version: Int
    let windows: Bool?
    let spaces: Spaces?
    let layouts: [LayoutPreset]?
    let views: [String: Int]?
    let copyPresets: [CopyPreset]?
    let templates: [StaticTemplate]?

    init(windows: Bool?, spaces: Spaces?, layouts: [LayoutPreset]?, views: [String: Int]?,
         copyPresets: [CopyPreset]?, templates: [StaticTemplate]?) {
        self.format = Self.format
        self.version = Self.version
        self.windows = windows
        self.spaces = spaces
        self.layouts = layouts
        self.views = views
        self.copyPresets = copyPresets
        self.templates = templates
    }

    var categories: [ConfigurationBackupCategory] {
        [windows.map { _ in .windows }, spaces.map { _ in .spaces },
         layouts.map { _ in .layouts }, views.map { _ in .views },
         copyPresets.map { _ in .copyPresets }, templates.map { _ in .templates }].compactMap { $0 }
    }

    func preview(_ category: ConfigurationBackupCategory) -> String {
        switch category {
        case .windows:
            windows == true ? "允许多个主窗口" : "使用单个主窗口"
        case .spaces:
            "更新 \(spaces?.configurations.count ?? 0) 个空间，保留其他空间"
        case .layouts:
            "替换为 \(layouts?.count ?? 0) 个预设"
        case .views:
            "恢复 \(views?.count ?? 0) 项目录大小偏好"
        case .copyPresets:
            "替换为 \(copyPresets?.count ?? 0) 个预设"
        case .templates:
            "替换为 \(templates?.count ?? 0) 条模板引用"
        }
    }

    static func decode(_ data: Data) throws -> Self {
        struct Header: Decodable { let format: String; let version: Int }

        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: data)
        guard header.format == Self.format, header.version == Self.version else {
            throw Failure.unsupportedFormat
        }
        let archive = try decoder.decode(Self.self, from: data)
        guard !archive.categories.isEmpty else { throw Failure.emptySelection }
        return archive
    }

    enum Failure: LocalizedError {
        case unsupportedFormat, emptySelection, unavailable, invalidCategory, windowModeUnavailable, invalidSpaces

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: "不支持此本机配置格式或版本。"
            case .emptySelection: "请选择至少一个类别。"
            case .unavailable: "无法读取或写入此类别的本机配置。"
            case .invalidCategory: "此类别包含无效或重复的配置。"
            case .windowModeUnavailable: "请先关闭其他主窗口，再恢复窗口行为。"
            case .invalidSpaces: "空间名称或快捷键与本机配置冲突。"
            }
        }
    }
}

@MainActor
struct ConfigurationBackupStore {
    struct Outcome: Identifiable {
        let category: ConfigurationBackupCategory
        let error: String?
        var id: ConfigurationBackupCategory { category }
    }

    let windowPolicy: MainWindowPolicy
    let windows: WindowSessionStore?
    let layouts: LayoutPresetStore?
    let views: DirectorySizePolicies
    let copy: CopyPresetStore
    let templates: StaticTemplateStore

    static var shared: Self {
        Self(windowPolicy: .shared, windows: .shared, layouts: .shared, views: .shared,
             copy: .shared, templates: .shared)
    }

    var available: [ConfigurationBackupCategory] {
        ConfigurationBackupCategory.allCases.filter {
            switch $0 {
            case .spaces: windows != nil
            case .layouts: layouts != nil
            default: true
            }
        }
    }

    func export(_ categories: Set<ConfigurationBackupCategory>) throws -> Data {
        try checkSelection(categories, available: available)
        let archive = ConfigurationBackup(
            windows: categories.contains(.windows) ? windowPolicy.allowsMultiple : nil,
            spaces: categories.contains(.spaces) ? windows.map {
                ConfigurationBackup.Spaces(configurations: $0.spaces, showsSingleSpace: $0.showsSingleSpace)
            } : nil,
            layouts: categories.contains(.layouts) ? layouts?.presets : nil,
            views: categories.contains(.views) ? views.savedPolicies : nil,
            copyPresets: categories.contains(.copyPresets) ? copy.presets : nil,
            templates: categories.contains(.templates) ? templates.templates : nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(archive)
    }

    func validate(_ archive: ConfigurationBackup, categories: Set<ConfigurationBackupCategory>) throws {
        try checkSelection(categories, available: archive.categories)
        for category in categories {
            switch category {
            case .windows:
                if archive.windows != windowPolicy.allowsMultiple, !windowPolicy.canChangeMode {
                    throw ConfigurationBackup.Failure.windowModeUnavailable
                }
            case .spaces:
                guard let windows, let spaces = archive.spaces, !spaces.configurations.isEmpty,
                      unique(spaces.configurations.map(\.id)) else { throw ConfigurationBackup.Failure.invalidCategory }
                let importedNames = spaces.configurations.map { $0.name.lowercased() }
                guard unique(importedNames) else { throw ConfigurationBackup.Failure.invalidSpaces }
                let all = windows.configurationRestoring(spaces.configurations)
                let names = all.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                guard !names.contains(""), unique(names), unique(all.compactMap(\.effectiveShortcut)),
                      all.compactMap(\.effectiveShortcut).allSatisfy(SpaceConfiguration.shortcuts.contains) else {
                    throw ConfigurationBackup.Failure.invalidSpaces
                }
            case .layouts:
                guard layouts != nil, let presets = archive.layouts else { throw ConfigurationBackup.Failure.unavailable }
                try LayoutPreset.validate(presets)
                let names = (LayoutPreset.BuiltIn.allCases.map(\.rawValue) + presets.map(\.name))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                guard !names.contains(""), unique(names) else { throw ConfigurationBackup.Failure.invalidCategory }
            case .views:
                guard let overrides = archive.views, DirectorySizePolicies.isValid(overrides) else {
                    throw ConfigurationBackup.Failure.invalidCategory
                }
            case .copyPresets:
                guard let presets = archive.copyPresets, unique(presets.map(\.id)),
                      unique(presets.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }),
                      presets.allSatisfy({
                          !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && (try? CopyTemplate($0.template)) != nil
                      }) else { throw ConfigurationBackup.Failure.invalidCategory }
            case .templates:
                guard let templates = archive.templates, unique(templates.map(\.id)),
                      unique(templates.map { $0.source.location }),
                      templates.allSatisfy({
                          let kind = $0.source.location.address.local.kind
                          return !$0.name.isEmpty && (kind == .file || kind == .directory)
                      }) else { throw ConfigurationBackup.Failure.invalidCategory }
            }
        }
    }

    /// Validate together, then let each selected store publish through its existing write path.
    func restore(_ archive: ConfigurationBackup, categories: Set<ConfigurationBackupCategory>) throws -> [Outcome] {
        try validate(archive, categories: categories)
        return archive.categories.filter(categories.contains).map { category in
            do {
                try apply(category, archive: archive)
                return Outcome(category: category, error: nil)
            } catch {
                return Outcome(category: category, error: error.localizedDescription)
            }
        }
    }

    private func apply(_ category: ConfigurationBackupCategory, archive: ConfigurationBackup) throws {
        switch category {
        case .windows:
            if let value = archive.windows { windowPolicy.setAllowsMultiple(value) }
        case .spaces:
            if let value = archive.spaces {
                try windows?.restoreConfiguration(spaces: value.configurations, showsSingleSpace: value.showsSingleSpace)
            }
        case .layouts:
            if let value = archive.layouts { try layouts?.replacePresets(with: value) }
        case .views:
            if let value = archive.views { views.replacePolicies(with: value) }
        case .copyPresets:
            if let value = archive.copyPresets { copy.replacePresets(with: value) }
        case .templates:
            if let value = archive.templates { templates.replaceTemplates(with: value) }
        }
    }

    private func checkSelection(
        _ categories: Set<ConfigurationBackupCategory>, available: [ConfigurationBackupCategory]
    ) throws {
        guard !categories.isEmpty else { throw ConfigurationBackup.Failure.emptySelection }
        guard categories.isSubset(of: Set(available)) else { throw ConfigurationBackup.Failure.unavailable }
    }

    private func unique<Value: Hashable>(_ values: [Value]) -> Bool {
        Set(values).count == values.count
    }
}
#endif
