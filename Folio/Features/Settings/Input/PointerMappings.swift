import Foundation

extension SettingsProfile {
    var pointerMappings: PointerMappings {
        guard case .pointerMappings(let mappings) = self[.pointerMappings] else { return .init() }
        return mappings
    }
}

/// A stroke is resolved only on release. Single directions can be prefixes
/// of longer gestures without firing their own action first.
enum PointerTrigger: String, CaseIterable {
    case sideBack, sideForward
    case left = "L", right = "R", up = "U", down = "D"
    case leftUp = "LU", leftDown = "LD", rightUp = "RU", rightDown = "RD"
    case upLeft = "UL", upRight = "UR", downLeft = "DL", downRight = "DR"
    case leftRight = "LR", rightLeft = "RL", upDown = "UD", downUp = "DU"

    var title: String {
        switch self {
        case .sideBack: "后退侧键"
        case .sideForward: "前进侧键"
        default: rawValue.map { ["L": "←", "R": "→", "U": "↑", "D": "↓"][$0] ?? "" }.joined(separator: " ")
        }
    }

    var defaultAction: PointerMappings.Action {
        switch self {
        case .sideBack, .left: .back
        case .sideForward, .right: .forward
        case .up: .parent
        default: .disabled
        }
    }
}

struct PointerMappings: Equatable {
    enum Panel: String, CaseIterable {
        case any, active, inactive

        var title: String {
            switch self {
            case .any: "全部面板"
            case .active: "当前面板"
            case .inactive: "非当前面板"
            }
        }
    }

    enum Object: String, CaseIterable {
        case any, file, directory, background

        var title: String {
            switch self {
            case .any: "全部对象"
            case .file: "文件"
            case .directory: "文件夹"
            case .background: "空白处"
            }
        }
    }

    // Restrict pointer shortcuts to commands that can run in the hit pane,
    // without selecting the object under the cursor or changing any files.
    enum Action: String, CaseIterable {
        case disabled, back, forward, parent, reverseSort, hiddenItems, quickFind, sortGroup
        case selectAll, clearSelection, invert

        var command: BrowserCommand? { ToolbarAction(rawValue: rawValue)?.command }
        var title: String { command?.result(in: nil).title ?? "不执行" }
    }

    struct Scope: Hashable {
        var panel: Panel = .any
        var object: Object = .any

        init(panel: Panel = .any, object: Object = .any) {
            self.panel = panel
            self.object = object
        }

        init(active: Bool, item: BrowserItem?) {
            panel = active ? .active : .inactive
            switch item?.kind {
            case .directory: object = .directory
            case .file, .application: object = .file
            case nil: object = .background
            }
        }
    }

    private struct Key: Hashable {
        let scope: Scope
        let trigger: PointerTrigger

        var sortKey: (String, String, String) {
            (scope.panel.rawValue, scope.object.rawValue, trigger.rawValue)
        }
    }

    private var edits: [Key: Action] = [:]
    var count: Int { edits.count }

    subscript(scope: Scope, trigger: PointerTrigger) -> Action? {
        get { edits[Key(scope: scope, trigger: trigger)] }
        set { edits[Key(scope: scope, trigger: trigger)] = newValue }
    }

    func action(for trigger: PointerTrigger, in scope: Scope) -> Action {
        self[scope, trigger] ?? fallback(for: trigger, in: scope)
    }

    func fallback(for trigger: PointerTrigger, in scope: Scope) -> Action {
        if scope.panel != .any, scope.object != .any {
            if let action = self[Scope(panel: scope.panel), trigger] { return action }
            if let action = self[Scope(object: scope.object), trigger] { return action }
        }
        return (scope == Scope() ? nil : self[Scope(), trigger]) ?? trigger.defaultAction
    }

    typealias Fields = [[String: String]]

    var fields: Fields {
        edits.sorted { $0.key.sortKey < $1.key.sortKey }.map { key, action in
            ["panel": key.scope.panel.rawValue, "object": key.scope.object.rawValue,
             "trigger": key.trigger.rawValue, "action": action.rawValue]
        }
    }

    init() {}

    init?(fields: Fields) {
        for field in fields {
            guard field.count == 4,
                  let panel = field["panel"].flatMap(Panel.init(rawValue:)),
                  let object = field["object"].flatMap(Object.init(rawValue:)),
                  let trigger = field["trigger"].flatMap(PointerTrigger.init(rawValue:)),
                  let action = field["action"].flatMap(Action.init(rawValue:)) else { return nil }
            let scope = Scope(panel: panel, object: object)
            guard self[scope, trigger] == nil else { return nil }
            self[scope, trigger] = action
        }
    }
}
