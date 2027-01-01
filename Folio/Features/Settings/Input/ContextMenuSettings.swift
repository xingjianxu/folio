import Foundation

extension SettingsProfile {
    var contextMenus: ContextMenuSettings {
        guard case .contextMenus(let settings) = self[.contextMenus] else { return .init() }
        return settings
    }
}

/// A scope is a permutation of its built-in slots. Submenu IDs only identify
/// presentation groups. They cannot reference actions or contain other groups.
struct ContextMenuSettings: Equatable {
    private(set) var overrides: [MenuScope: ContextMenuLayout] = [:]

    subscript(scope: MenuScope) -> ContextMenuLayout {
        get { overrides[scope] ?? ContextMenuLayout(scope) }
        set { overrides[scope] = newValue == ContextMenuLayout(scope) ? nil : newValue }
    }

    var isValid: Bool { overrides.allSatisfy { $1.isValid(for: $0) } }

    var fields: [String: Any] {
        var values = [String: Any]()
        for (scope, layout) in overrides {
            values[scope.rawValue] = ["services": layout.services, "items": layout.rows.map {
                ["action": $0.action.rawValue, "group": $0.group.rawValue, "display": $0.display.rawValue]
            }]
        }
        return values
    }

    init() {}

    init?(fields: [String: Any]) {
        for (name, value) in fields {
            guard let scope = MenuScope(rawValue: name), let object = value as? [String: Any],
                  object.count == 2, let services = object["services"] as? NSNumber,
                  CFGetTypeID(services) == CFBooleanGetTypeID(),
                  let rows = object["items"] as? [[String: String]]
            else { return nil }
            let retired = rows.filter { $0["action"] == "toggleItemPin" }
            guard retired.count <= 1, retired.isEmpty || scope.supportsServices,
                  rows.count - retired.count <= scope.actions.count else { return nil }
            var layout = ContextMenuLayout(scope)
            layout.services = services.boolValue
            layout.rows = []
            for row in rows {
                guard row.count == 3, let id = row["action"],
                      let group = row["group"].flatMap(ContextMenuLayout.Group.init(rawValue:)),
                      let display = row["display"].flatMap(ContextMenuLayout.Display.init(rawValue:))
                else { return nil }
                if id == "toggleItemPin" { continue }
                guard let action = ContextAction(rawValue: id) else { return nil }
                layout.rows.append(.init(action: action, group: group, display: display))
            }
            // A valid older file menu contains every other slot exactly once.
            if scope == .directory,
               !layout.rows.contains(where: { $0.action == .openDirectoryTab || $0.action == .openDirectoryPane }),
               let index = layout.rows.firstIndex(where: { $0.action == .open }) {
                layout.rows.insert(contentsOf: [.init(action: .openDirectoryTab), .init(action: .openDirectoryPane)],
                                   at: index + 1)
            }
            if scope.actions.contains(.compressFiles), !layout.rows.contains(where: { $0.action == .compressFiles }),
               let index = layout.rows.firstIndex(where: { $0.action == .collect }) {
                layout.rows.insert(.init(action: .compressFiles), at: index + 1)
            }
            if scope.actions.contains(.quickZIP), !layout.rows.contains(where: { $0.action == .quickZIP }),
               let index = layout.rows.firstIndex(where: { $0.action == .compressFiles }) {
                layout.rows.insert(.init(action: .quickZIP), at: index)
            }
            if scope.actions.contains(.favorite), !layout.rows.contains(where: { $0.action == .favorite }) {
                let anchor: ContextAction = switch scope {
                case .tab: .pin
                case .background: .newFile
                case .result: .move
                default: .collect
                }
                guard let index = layout.rows.firstIndex(where: { $0.action == anchor }) else { return nil }
                layout.rows.insert(.init(action: .favorite), at: scope.supportsServices ? index : index + 1)
            }
            if scope == .background, !layout.rows.contains(where: { $0.action == .newClipboardFile }),
               let index = layout.rows.firstIndex(where: { $0.action == .newFile }) {
                layout.rows.insert(.init(action: .newClipboardFile), at: index + 1)
            }
            if scope == .background, !layout.rows.contains(where: { $0.action == .refresh }),
               let index = layout.rows.firstIndex(where: { $0.action == .parent }) {
                layout.rows.insert(.init(action: .refresh), at: index + 1)
            }
            guard layout.isValid(for: scope) else { return nil }
            self[scope] = layout
        }
    }
}
