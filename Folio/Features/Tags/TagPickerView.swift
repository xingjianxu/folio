import SwiftUI

/// Inline / popover tag picker supporting keyboard completion, quick creation,
/// tristate toggle for multi-selection, and recently/frequently used lists.
struct TagPickerView: View {
    let tags: TagSession
    let itemRefs: [TagItemRef]
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var highlightedIndex = 0
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmed
        let matches = tags.suggestions(for: trimmed)
        let hasExactMatch = !normalized.isEmpty && matches.contains {
            $0.tag.name.localizedCaseInsensitiveCompare(normalized) == .orderedSame
        }
        let recents = normalized.isEmpty ? tags.recentTags(limit: 5) : []
        let frequents = normalized.isEmpty ? tags.frequentTags(limit: 5) : []

        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.small) {
            HStack(spacing: 6) {
                Image(systemName: "tag")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("输入标签名称或 #筛选", text: $query)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .focusedValue(\.browserCommandFocus, .text)
                    .accessibilityIdentifier("tagPickerField")
                    .onKeyPress(.downArrow) {
                        highlightedIndex = min(highlightedIndex + 1, max(matches.count - 1, 0))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        highlightedIndex = max(highlightedIndex - 1, 0)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        guard matches.indices.contains(highlightedIndex) else { return .ignored }
                        query = matches[highlightedIndex].tag.name
                        return .handled
                    }
                    .onKeyPress(.return) {
                        if matches.indices.contains(highlightedIndex) {
                            apply(matches[highlightedIndex].tag.id)
                            return .handled
                        }
                        if !normalized.isEmpty && !hasExactMatch {
                            createAndApply(normalized)
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPress(.escape) {
                        onDismiss()
                        return .handled
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空输入")
                }
                Button("完成", action: onDismiss)
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("tagPickerDone")
            }
            .padding(6)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !normalized.isEmpty && !hasExactMatch {
                        Button {
                            createAndApply(normalized)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                Text("新建并添加「\(normalized)」")
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("tagPickerCreate")
                    }

                    if !recents.isEmpty {
                        sectionHeader("最近使用")
                        ForEach(recents) { tag in
                            tagRow(tag, path: tags.path(for: tag.id), alias: nil, isHighlighted: false)
                        }
                    }

                    if !frequents.isEmpty {
                        sectionHeader("常用标签")
                        ForEach(frequents) { tag in
                            tagRow(tag, path: tags.path(for: tag.id), alias: nil, isHighlighted: false)
                        }
                    }

                    if !normalized.isEmpty || (recents.isEmpty && frequents.isEmpty) {
                        if !matches.isEmpty {
                            sectionHeader(normalized.isEmpty ? "全部标签" : "匹配建议")
                        }
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                            tagRow(
                                match.tag,
                                path: match.path,
                                alias: match.matchedAlias,
                                isHighlighted: index == highlightedIndex
                            )
                        }
                    } else if !matches.isEmpty {
                        sectionHeader("全部标签")
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                            tagRow(
                                match.tag,
                                path: match.path,
                                alias: match.matchedAlias,
                                isHighlighted: index == highlightedIndex
                            )
                        }
                    }

                    if matches.isEmpty && normalized.isEmpty {
                        Text("暂无标签")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(FolioVisualStyle.Spacing.medium)
        .frame(width: 250)
        .onAppear {
            highlightedIndex = 0
            fieldFocused = true
        }
        .onChange(of: query) {
            highlightedIndex = 0
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func tagRow(_ tag: TagRecord, path: String, alias: String?, isHighlighted: Bool) -> some View {
        let state = tags.selectionState(for: tag.id, in: itemRefs)
        return Button {
            apply(tag.id)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: state.symbolName)
                    .font(.caption)
                    .foregroundStyle(state == .off ? Color.secondary : tag.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tag.name)
                        .lineLimit(1)
                    if path != tag.name || alias != nil {
                        Text(alias.map { "\(path) · 别名: \($0)" } ?? path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text("\(tag.usageCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(isHighlighted ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tag.name)
        .accessibilityValue(state.accessibilityValue)
        .accessibilityIdentifier("tagPicker.option.\(tag.id)")
    }

    private func apply(_ tagID: TagID) {
        do {
            try tags.toggleTag(tagID, for: itemRefs)
        } catch {
            tags.errorMessage = error.localizedDescription
        }
    }

    private func createAndApply(_ name: String) {
        do {
            let created = try tags.createTag(CreateTagInput(name: name))
            try tags.assign([created.id], to: itemRefs)
            query = ""
        } catch {
            tags.errorMessage = error.localizedDescription
        }
    }
}
