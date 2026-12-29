import Foundation

struct SettingsFilter {
    var query = ""
    var group: SettingGroup?
    var modifiedOnly = false

    func sections(in profile: SettingsProfile) -> [(group: SettingGroup, keys: [SettingKey])] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return SettingGroup.allCases.compactMap { category in
            guard group == nil || group == category else { return nil }
            let keys = SettingKey.allCases.filter { key in
                guard key.definition.group == category,
                      !modifiedOnly || profile.overrides[key] != nil else { return false }
                let text = key.searchableText(for: profile[key])
                return terms.allSatisfy { text.localizedStandardContains(String($0)) }
            }
            return keys.isEmpty ? nil : (category, keys)
        }
    }
}

private extension SettingKey {
    func searchableText(for value: SettingValue) -> String {
        var fields = [rawValue, definition.group.rawValue, definition.title]
        if let page = SettingsPage.allCases.first(where: { $0.keys.contains(self) }) {
            fields.append(page.rawValue)
            if let section = page.sections.first(where: { $0.keys.contains(self) }) {
                fields.append(section.title)
            }
            if page == .shortcuts { fields.append("热键") }
        }
        if definition.group == .appearance { fields.append("主题") }
        switch value {
        case let .flag(enabled): fields.append(String(enabled))
        case let .integer(number): fields.append(String(number))
        case .locationItems: fields += SidebarPlace.allCases.map(\.title)
        case .contextMenus: fields += MenuScope.allCases.map(\.title)
        case .pointerMappings: fields += PointerMappings.Action.allCases.map(\.title)
        case .shortcuts(let tables): fields += tables.rows.map(\.keyTitle) + ShortcutCatalog.commands.map { $0.result(in: nil).title }
        case .formatting(let rules): fields += rules.flatMap { $0.conditions.map(\.value) + [$0.target] }
        case .visibility(let layers): fields += layers.flatMap { $0.rules.map(\.pattern) }
        case .choice: break
        }
        switch definition.control {
        case .locationItems: fields += ["拖拽", "排序", "存储设备", "U 盘"]
        case .contextMenus: fields += ["子菜单", "系统服务", "条件显示", "Option"]
        case .pointerMappings: fields += ["轨迹", "手势", "侧键", "面板", "对象", "捏合", "旋转"]
        case .shortcuts: fields += ["按键反查", "键位", "冲突", "连续按键"]
        case .formatting: fields += FormattingRule.Condition.Kind.allCases.map(\.title) + ["样式模板", "角标", "优先级"]
        case .visibility: fields += VisibilityRule.Kind.allCases.map(\.title) + ["全局", "空间", "目录"]
        case .toggle: break
        case let .picker(_, options):
            fields += options.flatMap { [$0.id, $0.title] }
        case let .integer(value, range):
            fields += [String(value), String(range.lowerBound), String(range.upperBound)]
        }
        return fields.joined(separator: " ")
    }
}
