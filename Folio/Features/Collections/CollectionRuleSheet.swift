import SwiftUI

private enum RuleField: String, CaseIterable, Identifiable {
    case name, path, `extension`, tag
    var id: Self { self }
    var title: String {
        switch self {
        case .name: "名称包含"
        case .path: "路径包含"
        case .extension: "扩展名是"
        case .tag: "标签是"
        }
    }
}

private enum RuleCombination: String, CaseIterable, Identifiable {
    case all, any, none
    var id: Self { self }
    var title: String {
        switch self {
        case .all: "符合所有条件"
        case .any: "符合任一条件"
        case .none: "不符合任何条件"
        }
    }
}

private struct RuleCriterion: Identifiable {
    let id = UUID()
    var field: RuleField = .name
    var text = ""
    var normalized: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var predicate: [String: Any] {
        switch field {
        case .name, .path: ["op": field.rawValue, "mode": "contains", "value": normalized]
        case .extension: ["op": field.rawValue, "one_of": [normalized]]
        case .tag: ["op": field.rawValue, "target": ["by": "name_or_alias", "value": normalized],
                    "include_descendants": true]
        }
    }

    init() {}

    init?(_ predicate: [String: Any]) {
        guard let op = predicate["op"] as? String, let field = RuleField(rawValue: op) else { return nil }
        switch field {
        case .name, .path:
            guard predicate["mode"] as? String == "contains", predicate["case_sensitive"] as? Bool != true,
                  let value = predicate["value"] as? String else { return nil }
            text = value
        case .extension:
            guard predicate["case_sensitive"] as? Bool != true,
                  let values = predicate["one_of"] as? [String], values.count == 1 else { return nil }
            text = values[0]
        case .tag:
            guard let target = predicate["target"] as? [String: String], target["by"] == "name_or_alias",
                  let value = target["value"], predicate["include_descendants"] as? Bool == true else { return nil }
            text = value
        }
        self.field = field
    }
}

struct CollectionRuleSheet: View {
    let collection: FolioCollectionRecord
    let save: (String?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var combination = RuleCombination.all
    @State private var criteria = [RuleCriterion()]
    @State private var advanced = false
    @State private var json = ""
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("动态条件 · " + collection.name).font(.headline)
            Text("规则匹配 Folio 已识别的文件，同时保留手动加入的引用。")
                .font(.callout).foregroundStyle(.secondary)
            if advanced {
                TextEditor(text: $json)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 145)
                    .accessibilityLabel("规则 JSON")
                    .accessibilityIdentifier("collectionRuleJSON")
            } else {
                Picker("匹配方式", selection: $combination) {
                    ForEach(RuleCombination.allCases) { option in Text(option.title).tag(option) }
                }
                ScrollView {
                    VStack {
                        ForEach($criteria) { $criterion in
                            HStack {
                                Picker("字段", selection: $criterion.field) {
                                    ForEach(RuleField.allCases) { field in Text(field.title).tag(field) }
                                }
                                .labelsHidden()
                                .fixedSize()
                                TextField("匹配值", text: $criterion.text)
                                    .accessibilityIdentifier("collectionRuleValue")
                                Button("移除条件", systemImage: "minus.circle") {
                                    criteria.removeAll { $0.id == criterion.id }
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .disabled(criteria.count == 1)
                            }
                        }
                    }
                }
                .frame(minHeight: 32, maxHeight: min(200, CGFloat(criteria.count) * 36))
                Button("添加条件", systemImage: "plus") {
                    criteria.append(RuleCriterion())
                }
                .disabled(criteria.count >= 12)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            HStack {
                if collection.hasPredicateJson {
                    Button("清除规则") { submit(nil) }.disabled(isSaving)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isSaving)
                Button("保存规则") { saveDraft() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("saveCollectionRule")
                    .disabled(isSaving || (advanced ? json.isEmpty : criteria.contains { $0.normalized.isEmpty }))
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear(perform: loadExisting)
        .interactiveDismissDisabled(isSaving)
    }

    private func loadExisting() {
        guard collection.hasPredicateJson else { return }
        json = collection.predicateJson
        if let parsed = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
           let root = parsed["predicate"] as? [String: Any],
           let result = parse(root) {
            combination = result.0
            criteria = result.1
        } else {
            advanced = true
        }
    }

    private func parse(_ root: [String: Any]) -> (RuleCombination, [RuleCriterion])? {
        let group: RuleCombination
        let nodes: [[String: Any]]
        switch root["op"] as? String {
        case "and", "or":
            guard let items = root["items"] as? [[String: Any]] else { return nil }
            nodes = items
            group = root["op"] as? String == "and" ? .all : .any
        case "not":
            guard let item = root["item"] as? [String: Any] else { return nil }
            if item["op"] as? String == "or", let items = item["items"] as? [[String: Any]] {
                nodes = items
            } else {
                nodes = [item]
            }
            group = .none
        default:
            nodes = [root]
            group = .all
        }
        let criteria = nodes.compactMap(RuleCriterion.init)
        return criteria.count == nodes.count && !criteria.isEmpty ? (group, criteria) : nil
    }

    private func saveDraft() {
        if advanced {
            submit(json)
            return
        }
        let items = criteria.map(\.predicate)
        guard let first = items.first else { return }
        let predicate: [String: Any] = switch combination {
        case .all: items.count == 1 ? first : ["op": "and", "items": items]
        case .any: items.count == 1 ? first : ["op": "or", "items": items]
        case .none: ["op": "not", "item": items.count == 1 ? first : ["op": "or", "items": items]]
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["version": 1, "predicate": predicate], options: [.sortedKeys])
            submit(String(decoding: data, as: UTF8.self))
        } catch {
            self.error = "无法保存此规则。"
        }
    }

    private func submit(_ json: String?) {
        isSaving = true
        error = nil
        Task {
            defer { isSaving = false }
            do {
                try await save(json)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
