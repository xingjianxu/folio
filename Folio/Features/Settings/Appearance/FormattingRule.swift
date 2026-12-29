import Foundation

struct FormattingRule: Codable, Equatable {
    var enabled = true
    var priority = 0
    var scope = VisibilityLayer.Scope.global
    var target = ""
    var conditions = [Condition()]
    var style = RowStyle.emphasis

    struct Condition: Codable, Equatable {
        enum Kind: String, CaseIterable, Codable {
            case file, directory, suffix, minimumBytes, maximumBytes, recentDays, olderDays
            case tag, empty, readOnly, symlink, gitClean, gitDirty

            var title: String {
                switch self {
                case .file: "文件"
                case .directory: "文件夹"
                case .suffix: "扩展名"
                case .minimumBytes: "大小至少（字节）"
                case .maximumBytes: "大小至多（字节）"
                case .recentDays: "最近修改（天内）"
                case .olderDays: "修改已超过（天）"
                case .tag: "标签名称"
                case .empty: "空目录"
                case .readOnly: "只读"
                case .symlink: "符号链接"
                case .gitClean: "Git 工作区干净"
                case .gitDirty: "Git 有未提交的更改"
                }
            }

            var takesValue: Bool {
                switch self {
                case .suffix, .minimumBytes, .maximumBytes, .recentDays, .olderDays, .tag: true
                default: false
                }
            }
        }
        var kind = Kind.file
        var value = ""

        var problem: String? {
            guard value.utf8.count <= 256, !value.utf8.contains(0) else { return "条件内容无效或超过 256 字节。" }
            switch kind {
            case .suffix:
                if value.isEmpty || value.contains(".") || value.contains("/") { return "请输入扩展名，例如 pdf。" }
            case .tag:
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请输入标签名称。" }
            case .minimumBytes, .maximumBytes:
                if UInt64(value) == nil { return "大小必须是非负整数。" }
            case .recentDays, .olderDays:
                if (UInt32(value) ?? 0) == 0 { return "天数必须是正整数。" }
            default:
                if !value.isEmpty { return "此条件无需填写内容。" }
            }
            return nil
        }
    }

    static func problem(in rules: [Self]) -> String? {
        guard rules.count <= 64 else { return "每个方案最多保存 64 条格式规则。" }
        for rule in rules {
            if let issue = VisibilityLayer.problem(in: [.init(scope: rule.scope, target: rule.target)]) {
                return issue
            }
            guard (0...999).contains(rule.priority) else { return "优先级应在 0 到 999 之间。" }
            guard (1...12).contains(rule.conditions.count) else { return "每条规则需要 1 到 12 个条件。" }
            for condition in rule.conditions {
                if let issue = condition.problem { return issue }
            }
            if rule.style == RowStyle() { return "请至少指定一种样式。" }
        }
        return nil
    }
}

struct RowStyle: Codable, Equatable {
    enum Tint: String, CaseIterable, Codable {
        case blue, purple, green, brown, pink
        var title: String {
            switch self {
            case .blue: "蓝色"
            case .purple: "紫色"
            case .green: "绿色"
            case .brown: "棕色"
            case .pink: "粉色"
            }
        }
    }
    enum Face: String, CaseIterable, Codable { case bold, italic, monospaced }
    enum Badge: String, CaseIterable, Codable { case star, heart, flag }
    enum Folder: String, CaseIterable, Codable { case filled, shared, circled }
    enum Opacity: String, CaseIterable, Codable { case full, medium, reduced }

    var name: Tint?
    var kind: Tint?
    var size: Tint?
    var modified: Tint?
    var attributes: Tint?
    var background: Tint?
    var face: Face?
    var badge: Badge?
    var folder: Folder?
    var opacity: Opacity?

    static let emphasis = Self(name: .purple, background: .purple, face: .bold, badge: .star)
    static let project = Self(name: .blue, background: .blue, face: .bold, folder: .filled)
    static let muted = Self(face: .italic, opacity: .reduced)

    mutating func apply(_ override: Self) {
        name = override.name ?? name
        kind = override.kind ?? kind
        size = override.size ?? size
        modified = override.modified ?? modified
        attributes = override.attributes ?? attributes
        background = override.background ?? background
        face = override.face ?? face
        badge = override.badge ?? badge
        folder = override.folder ?? folder
        opacity = override.opacity ?? opacity
    }
}

extension Array where Element == FormattingRule {
    var fields: [[String: Any]] {
        map { rule in
            let style = rule.style
            let values: [String: String?] = [
                "name": style.name?.rawValue, "kind": style.kind?.rawValue, "size": style.size?.rawValue,
                "modified": style.modified?.rawValue, "attributes": style.attributes?.rawValue,
                "background": style.background?.rawValue, "face": style.face?.rawValue,
                "badge": style.badge?.rawValue, "folder": style.folder?.rawValue, "opacity": style.opacity?.rawValue
            ]
            return [
                "enabled": rule.enabled, "priority": rule.priority, "scope": rule.scope.rawValue, "target": rule.target,
                "conditions": rule.conditions.map { ["kind": $0.kind.rawValue, "value": $0.value] },
                "style": values.compactMapValues { $0 }
            ]
        }
    }

    init?(fields: [[String: Any]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields),
              let rules = try? JSONDecoder().decode(Self.self, from: data),
              (rules.fields as NSArray).isEqual(to: fields) else { return nil }
        self = rules
    }
}
