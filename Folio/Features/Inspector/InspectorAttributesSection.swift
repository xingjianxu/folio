import SwiftUI

/// Dynamically renders typed attribute editors from `AttributeDefinitionRecord`s inside
/// `SelectionInspector`. Supports multi-selection mixed values, single-field patches,
/// read-only locking, clearable ratings, and conflict recovery banners preserving drafts.
struct InspectorAttributesSection: View {
    let items: [BrowserItem]
    let session: AttributeSession
    var projectScope: AttributeScope?
    var projectAvailable = true
    var relations: InspectorRelationContext?
    var formulas: InspectorFormulaContext?

    var body: some View {
        let itemKeys = AttributeSession.itemKeys(for: items)
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
            section(.global, itemKeys: itemKeys)
            if let projectScope {
                Divider()
                section(projectScope, itemKeys: itemKeys)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspectorAttributesSection")
    }

    private func section(_ scope: AttributeScope, itemKeys: [String]) -> some View {
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
            HStack(spacing: 4) {
                Text(scope.label)
                    .font(FolioVisualStyle.TextRole.detail.font)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(scope == .global ? "inspectorGlobalAttributes" : "inspectorProjectAttributes")
                Spacer()
                if scope == .global, session.testControlsEnabled, !itemKeys.isEmpty {
                    Button("模拟冲突") {
                        session.simulateExternalUpdate(
                            fieldKey: "notes", for: itemKeys, value: .text("其他窗口已更新的新备注")
                        )
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("simulateAttributeConflict")
                }
            }

            if scope == .global, let error = session.errorMessage,
               !session.conflicts.values.contains(where: { $0.message == error }) {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("inspectorAttributesError")
            }

            if scope != .global, !projectAvailable {
                Text("部分所选文件已不在当前集合中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(session.definitions(scope: scope).filter { $0.valueType != .formula }) { definition in
                    AttributeFieldRow(definition: definition, itemKeys: itemKeys, session: session, relations: relations?.environment)
                }
                if let relations {
                    InspectorRelationDefinitionButton(scope: scope, create: relations.define)
                }
                if let formulas {
                    InspectorFormulaSection(
                        scope: scope,
                        fields: session.definitions(scope: scope),
                        globalFields: scope == .global ? [] : session.definitions(scope: .global),
                        itemKeys: itemKeys,
                        context: formulas
                    )
                }
            }
        }
    }
}

struct AttributeFieldRow: View {
    let definition: AttributeDefinitionRecord
    let itemKeys: [String]
    let session: AttributeSession
    let relations: InspectorRelationEnvironment?
    var canSubmit: () -> Bool = { true }
    var didSave: () -> Void = {}

    @State private var textInput = ""
    @State private var secondaryInput = ""
    @State private var numberInput = ""
    @State private var urlInput = ""
    @State private var colorInput = "#3A86E8"
    @State private var dateValue = Date()
    @State private var progressDraft: Double = 0
    @State private var isEditing = false

    private var selectionSignature: String {
        AttributeSession.selectionSignature(for: itemKeys)
    }

    private var accessibilityFieldKey: String {
        definition.scope == .global ? definition.fieldKey : "project.\(definition.fieldKey)"
    }

    private var isSaving: Bool {
        session.isSaving(definition.fieldKey, itemKeys: itemKeys, scope: definition.scope)
    }

    private var syncToken: String {
        "\(selectionSignature)#\(session.revision)#\(definition.fieldKey)"
    }

    var body: some View {
        let value = session.selectionValue(for: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope)
        let conflict = session.conflict(for: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(definition.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if definition.readOnly {
                    Label("只读", systemImage: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("inspectorAttrReadOnly.\(accessibilityFieldKey)")
                } else if value == .mixed {
                    Text("多个值")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("inspectorAttrMixed.\(accessibilityFieldKey)")
                }
                Spacer(minLength: 0)
            }

            if definition.valueType == .relation, let relations {
                InspectorRelationField(
                    value: value, context: relations, fieldKey: accessibilityFieldKey,
                    readOnly: definition.readOnly || isSaving, revision: session.revision,
                    apply: { apply($0.map(AttributeValue.relation)) }
                )
            } else {
                editor(for: value)
                    .disabled(definition.readOnly || isSaving)
            }

            if let conflict {
                conflictBanner(conflict).disabled(isSaving)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspectorAttr.\(accessibilityFieldKey)")
        .onAppear { syncDrafts(from: value, force: true) }
        .onChange(of: syncToken) { _, _ in
            // Preserve local draft when a conflict exists or the user is actively typing.
            if conflict == nil, !isEditing {
                syncDrafts(from: value, force: true)
            }
        }
    }

    @ViewBuilder
    private func editor(for value: AttributeSelectionValue) -> some View {
        if definition.readOnly {
            readOnlyDisplay(value)
        } else {
            switch definition.valueType {
            case .text:
                textEditor(value)
            case .number:
                numberEditor(value)
            case .boolean:
                booleanEditor(value)
            case .date:
                dateEditor(value)
            case .dateTime:
                dateTimeEditor(value)
            case .range:
                rangeEditor(value)
            case .url:
                urlEditor(value)
            case .color:
                colorEditor(value)
            case .rating:
                ratingEditor(value)
            case .progress:
                progressEditor(value)
            case .relation, .formula:
                readOnlyDisplay(value)
            case .singleSelect:
                singleSelectEditor(value)
            case .multiSelect:
                multiSelectEditor()
            }
        }
    }

    private func readOnlyDisplay(_ value: AttributeSelectionValue) -> some View {
        let text: String = {
            switch value {
            case .empty: "—"
            case .mixed: "多个值"
            case let .single(val): val.displayText(using: definition)
            }
        }()
        return Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("\(definition.label)，\(text)，只读")
            .accessibilityValue("只读")
            .accessibilityIdentifier("inspectorAttrValue.\(accessibilityFieldKey)")
    }

    private func textEditor(_ value: AttributeSelectionValue) -> some View {
        let placeholder = value == .mixed ? "多个值（输入统一修改）" : "输入\(definition.label)"
        return VStack(alignment: .leading, spacing: 4) {
            if definition.isMultiline {
                TextField(placeholder, text: $textInput, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .accessibilityIdentifier("inspectorAttrInput.\(accessibilityFieldKey)")
                    .onChange(of: textInput) { _, newText in
                        if isEditing || newText != initialText(value) {
                            isEditing = true
                            session.beginDraft(fieldKey: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope, text: newText)
                        }
                    }
            } else {
                TextField(placeholder, text: $textInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .accessibilityIdentifier("inspectorAttrInput.\(accessibilityFieldKey)")
                    .onChange(of: textInput) { _, newText in
                        if isEditing || newText != initialText(value) {
                            isEditing = true
                            session.beginDraft(fieldKey: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope, text: newText)
                        }
                    }
                    .onSubmit { saveText() }
            }
            if isEditing {
                HStack(spacing: 6) {
                    Button("保存") { saveText() }
                        .font(.caption2)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .accessibilityIdentifier("inspectorAttrSave.\(accessibilityFieldKey)")
                    Button("取消") {
                        isEditing = false
                        session.clearDraft(fieldKey: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope)
                        syncDrafts(from: value, force: true)
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                    .controlSize(.mini)
                }
            }
        }
    }

    private func numberEditor(_ value: AttributeSelectionValue) -> some View {
        HStack(spacing: 4) {
            TextField(value == .mixed ? "多个值" : "数字", text: $numberInput)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .accessibilityIdentifier("inspectorAttrInput.\(accessibilityFieldKey)")
                .onSubmit { saveNumber() }
            Button("保存") { saveNumber() }
                .font(.caption2)
                .controlSize(.mini)
                .accessibilityIdentifier("inspectorAttrSave.\(accessibilityFieldKey)")
        }
    }

    private func booleanEditor(_ value: AttributeSelectionValue) -> some View {
        let isOn: Bool = {
            if case let .single(.boolean(flag)) = value { return flag }
            return false
        }()
        let caption: String = {
            switch value {
            case .mixed: "部分已选"
            case .empty: "未设置"
            case let .single(.boolean(flag)): flag ? "已开启" : "已关闭"
            default: "未设置"
            }
        }()
        return Button {
            let next = value == .mixed ? true : !isOn
            apply(.boolean(next))
        } label: {
            HStack(spacing: 5) {
                Image(systemName: value == .mixed ? "minus.square.fill" : (isOn ? "checkmark.square.fill" : "square"))
                    .foregroundStyle(value == .mixed ? .orange : (isOn ? Color.accentColor : .secondary))
                Text(caption)
                    .font(.caption)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(definition.label)，\(caption)")
        .accessibilityValue(caption)
        .accessibilityIdentifier("inspectorAttrToggle.\(accessibilityFieldKey)")
    }

    private func dateEditor(_ value: AttributeSelectionValue) -> some View {
        HStack(spacing: 4) {
            TextField(value == .mixed ? "多个值" : "YYYY-MM-DD", text: $textInput)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .accessibilityIdentifier("inspectorAttrInput.\(accessibilityFieldKey)")
                .onSubmit { saveDate() }
            Button("保存") { saveDate() }
                .font(.caption2)
                .controlSize(.mini)
                .accessibilityIdentifier("inspectorAttrSave.\(accessibilityFieldKey)")
        }
    }

    private func dateTimeEditor(_ value: AttributeSelectionValue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            DatePicker(
                "",
                selection: $dateValue,
                displayedComponents: [.date, .hourAndMinute]
            )
            .labelsHidden()
            .controlSize(.mini)
            .accessibilityIdentifier("inspectorAttrDateTime.\(accessibilityFieldKey)")
            HStack(spacing: 6) {
                Button("应用时间") {
                    apply(.dateTime(dateValue))
                }
                .font(.caption2)
                .controlSize(.mini)
                .accessibilityIdentifier("inspectorAttrSave.\(accessibilityFieldKey)")
                if value != .empty {
                    Button("清除") {
                        apply(nil)
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("inspectorAttrClear.\(accessibilityFieldKey)")
                }
            }
        }
    }

    private func rangeEditor(_ value: AttributeSelectionValue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                TextField(value == .mixed ? "多个值" : "开始 YYYY-MM-DD", text: $textInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption2)
                    .accessibilityIdentifier("inspectorAttrInput.\(accessibilityFieldKey)")
                Text("–").font(.caption2).foregroundStyle(.secondary)
                TextField("结束", text: $secondaryInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption2)
                    .accessibilityIdentifier("inspectorAttrEnd.\(accessibilityFieldKey)")
            }
            Button("保存范围") {
                let s = textInput.trimmingCharacters(in: .whitespacesAndNewlines)
                let e = secondaryInput.trimmingCharacters(in: .whitespacesAndNewlines)
                apply(.range(start: s, end: e))
            }
            .font(.caption2)
            .controlSize(.mini)
            .accessibilityIdentifier("inspectorAttrSave.\(accessibilityFieldKey)")
        }
    }

    private func urlEditor(_ value: AttributeSelectionValue) -> some View {
        HStack(spacing: 4) {
            TextField(value == .mixed ? "多个值" : "https://...", text: $urlInput)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .accessibilityIdentifier("inspectorAttrInput.\(accessibilityFieldKey)")
                .onSubmit { saveURL() }
            Button("保存") { saveURL() }
                .font(.caption2)
                .controlSize(.mini)
                .accessibilityIdentifier("inspectorAttrSave.\(accessibilityFieldKey)")
        }
    }

    private func colorEditor(_ value: AttributeSelectionValue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                ForEach(AttributeColorParser.presets, id: \.hex) { preset in
                    let isSelected: Bool = {
                        if case let .single(.color(hex)) = value { return hex == preset.hex }
                        return false
                    }()
                    Button {
                        colorInput = preset.hex
                        apply(.color(preset.hex))
                    } label: {
                        Circle()
                            .fill(AttributeColorParser.color(from: preset.hex) ?? .accentColor)
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle().strokeBorder(.primary.opacity(isSelected ? 0.9 : 0.15), lineWidth: isSelected ? 1.5 : 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                    .accessibilityLabel("颜色 \(preset.name)")
                    .accessibilityIdentifier("inspectorAttrColor.\(accessibilityFieldKey).\(preset.hex)")
                }
            }
            HStack(spacing: 4) {
                TextField("#RRGGBB", text: $colorInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption2)
                    .accessibilityIdentifier("inspectorAttrInput.\(accessibilityFieldKey)")
                Button("应用") {
                    apply(.color(colorInput))
                }
                .font(.caption2)
                .controlSize(.mini)
                .accessibilityIdentifier("inspectorAttrSave.\(accessibilityFieldKey)")
            }
        }
    }

    private func ratingEditor(_ value: AttributeSelectionValue) -> some View {
        let currentStars: Int? = {
            if case let .single(.rating(stars)) = value { return stars }
            return nil
        }()
        return HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { star in
                let filled = (currentStars ?? 0) >= star
                Button {
                    apply(.rating(star))
                } label: {
                    Image(systemName: filled ? "star.fill" : (value == .mixed ? "star.leadinghalf.filled" : "star"))
                        .font(.caption)
                        .foregroundStyle(filled ? .yellow : (value == .mixed ? .orange : .secondary))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(star) 星")
                .accessibilityValue(filled ? "已选" : "未选")
                .accessibilityIdentifier("inspectorAttrRating.\(accessibilityFieldKey).\(star)")
            }
            Spacer(minLength: 4)
            if currentStars != nil || value == .mixed {
                Button("清除") {
                    apply(nil)
                }
                .font(.caption2)
                .buttonStyle(.borderless)
                .accessibilityLabel("清除评分")
                .accessibilityIdentifier("inspectorAttrClear.\(accessibilityFieldKey)")
            }
        }
    }

    private func progressEditor(_ value: AttributeSelectionValue) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Slider(value: $progressDraft, in: 0...100, step: 5) { editing in
                    if !editing {
                        apply(.progress(progressDraft))
                    }
                }
                .controlSize(.mini)
                .accessibilityIdentifier("inspectorAttrProgress.\(accessibilityFieldKey)")
                Text("\(Int(progressDraft.rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .frame(width: 32, alignment: .trailing)
            }
        }
    }

    private func singleSelectEditor(_ value: AttributeSelectionValue) -> some View {
        let currentLabel: String = {
            switch value {
            case .empty: "未选择"
            case .mixed: "多个值"
            case let .single(val): val.displayText(using: definition)
            }
        }()
        return Menu {
            ForEach(definition.options) { option in
                Button(option.label) {
                    apply(.singleSelect(option.id))
                }
            }
            if value != .empty {
                Divider()
                Button("清除选择") {
                    apply(nil)
                }
            }
        } label: {
            HStack {
                Text(currentLabel)
                    .font(.caption)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .controlSize(.small)
        .accessibilityLabel("\(definition.label)，\(currentLabel)")
        .accessibilityValue(currentLabel)
        .accessibilityIdentifier("inspectorAttrSelect.\(accessibilityFieldKey)")
    }

    private func multiSelectEditor() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(definition.options) { option in
                let state = session.multiSelectOptionState(
                    fieldKey: definition.fieldKey,
                    optionID: option.id,
                    itemKeys: itemKeys, scope: definition.scope
                )
                Button {
                    Task {
                        guard canSubmit() else { return }
                        if await session.toggleMultiSelectOption(
                            fieldKey: definition.fieldKey, optionID: option.id,
                            for: itemKeys, scope: definition.scope
                        ) { didSave() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: state.symbolName)
                            .font(.caption2)
                            .foregroundStyle(option.tint)
                        Text(option.label)
                            .font(.caption)
                            .lineLimit(1)
                        if state == .mixed {
                            Text("部分")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(definition.label) \(option.label)")
                .accessibilityValue(state.accessibilityValue)
                .accessibilityIdentifier("inspectorAttrOption.\(accessibilityFieldKey).\(option.id)")
            }
        }
    }

    private func conflictBanner(_ conflict: AttributeConflictState) -> some View {
        let latestSummary = conflict.latestValues.values.compactMap { val in
            val?.displayText(using: definition)
        }.first ?? "（空）"
        let draftSummary = conflict.draftText ?? conflict.draftValue?.displayText(using: definition) ?? "（空）"

        return VStack(alignment: .leading, spacing: 4) {
            Text(conflict.message)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.orange)
            Text("最新值：\(latestSummary)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("inspectorAttrConflictLatest.\(accessibilityFieldKey)")
            Text("草稿：\(draftSummary)")
                .font(.caption2)
                .foregroundStyle(.primary)
                .accessibilityIdentifier("inspectorAttrConflictDraft.\(accessibilityFieldKey)")
            HStack(spacing: 6) {
                Button("重试应用草稿") {
                    Task {
                        guard canSubmit() else { return }
                        if await session.retryConflict(fieldKey: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope) {
                            isEditing = false
                            didSave()
                        }
                    }
                }
                .font(.caption2)
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .accessibilityIdentifier("attributeConflictRetry.\(accessibilityFieldKey)")
                Button("采用当前值") {
                    session.acceptCurrent(fieldKey: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope)
                    isEditing = false
                    let refreshed = session.selectionValue(for: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope)
                    syncDrafts(from: refreshed, force: true)
                }
                .font(.caption2)
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .accessibilityIdentifier("attributeConflictAccept.\(accessibilityFieldKey)")
            }
        }
        .padding(6)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspectorAttrConflict.\(accessibilityFieldKey)")
    }

    // MARK: - Draft sync & saves

    private func initialText(_ value: AttributeSelectionValue) -> String {
        if case let .single(.text(str)) = value { return str }
        return ""
    }

    private func syncDrafts(from value: AttributeSelectionValue, force: Bool) {
        if force, let cached = session.draftText(fieldKey: definition.fieldKey, itemKeys: itemKeys, scope: definition.scope) {
            textInput = cached
            return
        }
        switch definition.valueType {
        case .text:
            textInput = initialText(value)
        case .number:
            if case let .single(.number(num)) = value {
                numberInput = AttributeValue.formatNumber(num)
            } else {
                numberInput = ""
            }
        case .date:
            if case let .single(.date(str)) = value {
                textInput = str
            } else {
                textInput = ""
            }
        case .dateTime:
            if case let .single(.dateTime(dt)) = value {
                dateValue = dt
            }
        case .range:
            if case let .single(.range(start, end)) = value {
                textInput = start
                secondaryInput = end
            } else {
                textInput = ""
                secondaryInput = ""
            }
        case .url:
            if case let .single(.url(str)) = value {
                urlInput = str
            } else {
                urlInput = ""
            }
        case .color:
            if case let .single(.color(hex)) = value {
                colorInput = hex
            }
        case .progress:
            if case let .single(.progress(pct)) = value {
                progressDraft = pct
            } else {
                progressDraft = 0
            }
        case .boolean, .rating, .singleSelect, .multiSelect, .relation, .formula:
            break
        }
    }

    private func apply(_ value: AttributeValue?, draftText: String? = nil) {
        Task {
            guard canSubmit() else { return }
            if await session.applyField(definition.fieldKey, value: value, to: itemKeys,
                                        scope: definition.scope, draftText: draftText) {
                isEditing = false
                didSave()
            }
        }
    }

    private func saveText() {
        let trimmedValue: AttributeValue? = textInput.isEmpty ? nil : .text(textInput)
        apply(trimmedValue, draftText: textInput)
    }

    private func saveNumber() {
        let trimmed = numberInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            apply(nil, draftText: "")
            return
        }
        guard let num = Double(trimmed) else {
            session.errorMessage = "请输入有效数字"
            return
        }
        apply(.number(num), draftText: trimmed)
    }

    private func saveDate() {
        let trimmed = textInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            apply(nil, draftText: "")
            return
        }
        apply(.date(trimmed), draftText: trimmed)
    }

    private func saveURL() {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            apply(nil, draftText: "")
            return
        }
        apply(.url(trimmed), draftText: trimmed)
    }
}
