import Foundation
import SwiftUI

enum InspectorFormulaOutput: Equatable, Sendable {
    case value(Double)
    case error(String)
    case mixed(hasErrors: Bool)

    init(result: FolioInspectorFormulaResult) throws {
        switch result.output {
        case let .value(value) where value.isFinite:
            self = .value(value)
        case let .error(error):
            self = .error(Self.message(for: error))
        default:
            throw InspectorFailure.invalidReply
        }
    }

    var label: String {
        switch self {
        case let .value(value): AttributeValue.formatNumber(value)
        case let .error(message): message
        case .mixed(hasErrors: true): "多个值，部分文件计算失败"
        case .mixed(hasErrors: false): "多个值"
        }
    }

    var isError: Bool {
        switch self {
        case .error, .mixed(hasErrors: true): true
        case .value, .mixed(hasErrors: false): false
        }
    }

    private static func message(for error: FolioInspectorFormulaResult.Error) -> String {
        switch error {
        case .invalidExpression: "公式表达式无效"
        case .unknownField: "未找到引用字段"
        case .invalidType: "引用字段的类型不支持此运算"
        case .divisionByZero: "不能除以零"
        case .cycle: "字段存在循环依赖"
        case .unavailableTarget: "关联目标不可用"
        case .limitExceeded: "公式超出计算限制"
        case .nonfinite: "计算结果超出数值范围"
        case .missingValue: "引用字段尚未填写"
        case .unspecified: "无法计算公式"
        }
    }
}

struct InspectorFormulaContext {
    let output: (String, [String]) -> InspectorFormulaOutput?
    let save: (AttributeScope, AttributeDefinitionRecord?, String, String) async throws -> Void
}

struct InspectorFormulaSection: View {
    let scope: AttributeScope
    let fields: [AttributeDefinitionRecord]
    let globalFields: [AttributeDefinitionRecord]
    let itemKeys: [String]
    let context: InspectorFormulaContext
    @State private var editor: Editor?

    private enum Editor: Identifiable {
        case create
        case edit(AttributeDefinitionRecord)

        var id: String { definition?.id ?? "new" }
        var definition: AttributeDefinitionRecord? {
            if case let .edit(definition) = self { return definition }
            return nil
        }
    }

    var body: some View {
        ForEach(fields.filter { $0.valueType == .formula }) { definition in
            let output = context.output(definition.id, itemKeys)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(definition.label).font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .accessibilityLabel("结果只读")
                    Spacer()
                    Button {
                        editor = .edit(definition)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("编辑公式")
                    .accessibilityLabel("编辑公式 \(definition.label)")
                    .accessibilityIdentifier("inspectorEditFormula.\(definition.fieldKey)")
                }
                Text(output?.label ?? "—")
                    .font(FolioVisualStyle.TextRole.detail.font)
                    .foregroundStyle(output?.isError == true ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("inspectorFormulaResult.\(definition.fieldKey)")
            }
        }
        Button("添加公式", systemImage: "function") { editor = .create }
            .buttonStyle(.borderless)
            .font(.caption)
            .accessibilityIdentifier(scope == .global ? "inspectorAddFormula" : "inspectorAddProjectFormula")
            .sheet(item: $editor) { editor in
                InspectorFormulaEditor(
                    definition: editor.definition, fields: fields, globalFields: globalFields
                ) { label, expression in
                    try await context.save(scope, editor.definition, label, expression)
                }
            }
    }
}

private struct InspectorFormulaEditor: View {
    @Environment(\.dismiss) private var dismiss
    let definition: AttributeDefinitionRecord?
    let fields: [AttributeDefinitionRecord]
    let globalFields: [AttributeDefinitionRecord]
    let save: (String, String) async throws -> Void
    @State private var label: String
    @State private var expression: String
    @State private var failure: String?
    @State private var saving = false

    init(
        definition: AttributeDefinitionRecord?,
        fields: [AttributeDefinitionRecord],
        globalFields: [AttributeDefinitionRecord],
        save: @escaping (String, String) async throws -> Void
    ) {
        self.definition = definition
        self.fields = fields
        self.globalFields = globalFields
        self.save = save
        _label = State(initialValue: definition?.label ?? "")
        _expression = State(initialValue: definition?.formulaExpression ?? "")
    }

    private var numericFields: [AttributeDefinitionRecord] {
        fields.filter { [.number, .rating, .progress, .formula].contains($0.valueType) }
    }

    private var globalNumericFields: [AttributeDefinitionRecord] {
        globalFields.filter { [.number, .rating, .progress, .formula].contains($0.valueType) }
    }

    private var relationFields: [AttributeDefinitionRecord] {
        (fields + globalFields.filter { global in !fields.contains { $0.fieldKey == global.fieldKey } })
            .filter { $0.valueType == .relation }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(definition == nil ? "添加公式" : "编辑公式").font(.headline)
            TextField("名称", text: $label)
                .accessibilityIdentifier("inspectorFormulaName")
            TextField("表达式", text: $expression, axis: .vertical)
                .lineLimit(3...5)
                .accessibilityIdentifier("inspectorFormulaExpression")
            HStack {
                Menu("插入字段") {
                    ForEach(numericFields) { field in
                        Button(field.label) { append("field(\(quoted(field.fieldKey)))") }
                    }
                    ForEach(globalNumericFields) { field in
                        Button("全局 · \(field.label)") { append("global(\(quoted(field.fieldKey)))") }
                    }
                }
                .disabled(numericFields.isEmpty && globalNumericFields.isEmpty)
                Menu("插入关联汇总") {
                    ForEach(relationFields) { field in
                        Button("\(field.label) · 计数") { append("count(\(quoted(field.fieldKey)))") }
                        Menu("\(field.label) · 求和") {
                            ForEach(numericFields + globalNumericFields) { target in
                                Button(target.label) {
                                    append("sum(\(quoted(field.fieldKey)), \(quoted(target.fieldKey)))")
                                }
                            }
                        }
                    }
                }
                .disabled(relationFields.isEmpty)
            }
            Text("支持数字、四则运算和括号。使用 field(\"字段键\") 引用字段，count(\"关联键\") 计数，sum(\"关联键\", \"数字字段键\") 求和。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("inspectorFormulaSaveError")
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { Task { await commit() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("inspectorSaveFormula")
            }
        }
        .padding(20)
        .frame(width: 440)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
    }

    private func append(_ snippet: String) {
        if !expression.isEmpty && expression.last?.isWhitespace == false { expression += " " }
        expression += snippet
    }

    private func quoted(_ key: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(key), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return text
    }

    private func commit() async {
        guard !saving else { return }
        saving = true
        failure = nil
        defer { saving = false }
        do {
            try await save(label, expression)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
