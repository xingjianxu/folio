import Foundation

struct VisibilityRule: Equatable, Codable {
    enum Kind: String, CaseIterable, Codable {
        case name, path, type, wildcard, regex

        var title: String {
            switch self {
            case .name: "名称"
            case .path: "路径"
            case .type: "类型"
            case .wildcard: "通配符"
            case .regex: "正则表达式"
            }
        }

        var hint: String {
            switch self {
            case .name: "完整名称，例如 README.md"
            case .path: "项目的绝对路径"
            case .type: ".log、file、directory、symlink 或 other"
            case .wildcard: "匹配完整名称，例如 *.tmp 或 Log?.txt"
            case .regex: "匹配名称，例如 ^Draft[0-9]+"
            }
        }
    }

    var kind = Kind.name
    var pattern = ""
    var enabled = true

    var problem: String? {
        guard (1...1024).contains(pattern.utf8.count), !pattern.utf8.contains(0) else {
            return "请输入不超过 1024 字节的规则。"
        }
        switch kind {
        case .path:
            if !pattern.hasPrefix("/") { return "项目路径必须以 / 开头。" }
        case .type:
            let suffix = pattern.dropFirst()
            guard ["file", "directory", "symlink", "other"].contains(pattern)
                    || (pattern.hasPrefix(".") && !suffix.isEmpty && !suffix.contains(".") && !suffix.contains("/"))
            else { return "请输入以点开头的扩展名或有效的类型。" }
        case .regex:
            guard (try? NSRegularExpression(pattern: pattern)) != nil else { return "正则表达式无效，请修改后再保存。" }
        case .name, .wildcard: break
        }
        return nil
    }

    var message: FolioVisibilityRule {
        var rule = FolioVisibilityRule()
        rule.kind = switch kind {
        case .name: .name
        case .path: .path
        case .type: .type
        case .wildcard: .wildcard
        case .regex: .regex
        }
        rule.pattern = pattern
        return rule
    }
}

struct VisibilityLayer: Equatable, Codable {
    enum Scope: String, Codable { case global, space, directory }
    var scope = Scope.global
    var target = ""
    var replace = false
    var rules: [VisibilityRule] = []

    static func problem(in layers: [Self]) -> String? {
        guard layers.count <= 64, layers.reduce(0, { $0 + $1.rules.count }) <= 64 else {
            return "每个方案最多保存 64 个范围和 64 条规则。"
        }
        var seen: Set<String> = []
        for layer in layers {
            switch layer.scope {
            case .global:
                guard layer.target.isEmpty, !layer.replace else { return "请检查全局范围。" }
            case .space:
                guard UUID(uuidString: layer.target)?.uuidString == layer.target else { return "请选择工作空间。" }
            case .directory:
                let path = layer.target
                guard path.hasPrefix("/"), !path.utf8.contains(0),
                      path == "/" || path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
                else { return "请填写目录的绝对路径，末尾无需斜杠。" }
            }
            guard seen.insert(layer.target).inserted else { return "范围重复，请在已有范围中添加规则。" }
            for rule in layer.rules {
                if let problem = rule.problem { return problem }
            }
        }
        return nil
    }
}

extension Array where Element == VisibilityLayer {
    // Keep the same strict schema for JSON edits, history and settings imports.
    var fields: [[String: Any]] {
        map { layer in
            ["scope": layer.scope.rawValue, "target": layer.target, "replace": layer.replace,
             "rules": layer.rules.map { ["kind": $0.kind.rawValue, "pattern": $0.pattern, "enabled": $0.enabled] }]
        }
    }

    init?(fields: [[String: Any]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields),
              let layers = try? JSONDecoder().decode(Self.self, from: data),
              (layers.fields as NSArray).isEqual(to: fields) else { return nil }
        self = layers
    }
}

struct VisibilitySettings: Equatable {
    var layers: [VisibilityLayer] = []
    var respectGitignore = false
    var showHidden = false

    init() {}

    init(profile: SettingsProfile, space: UUID?) {
        showHidden = profile[.showHidden] == .flag(true)
        respectGitignore = profile[.respectGitignore] == .flag(true)
        guard case .visibility(let saved) = profile[.visibility] else { return }
        layers = saved.filter { $0.scope == .global }
        layers += saved.filter { $0.scope == .space && $0.target == space?.uuidString }
        layers += saved.filter { $0.scope == .directory }.sorted { $0.target.utf8.count < $1.target.utf8.count }
    }

    func resolved(at location: FolioLocation) -> FolioDirectoryVisibility? {
        guard location.address.local.kind == .directory, !layers.isEmpty || respectGitignore else { return nil }
        let path = String(data: location.address.local.path, encoding: .utf8)
        var result = FolioDirectoryVisibility()
        result.respectGitignore = respectGitignore
        for layer in layers {
            if layer.scope == .directory, layer.target != "/", layer.target != path,
               path?.hasPrefix(layer.target + "/") != true { continue }
            if layer.replace { result = FolioDirectoryVisibility() }
            result.rules += layer.rules.filter(\.enabled).map(\.message)
        }
        return result.rules.isEmpty && !result.respectGitignore ? nil : result
    }
}
