import SwiftUI

/// Multi-selection tag editing section displayed inside `SelectionInspector`.
/// Uses tristate badges so mixed selections only mutate the explicitly toggled tag.
struct InspectorTagsSection: View {
    let items: [BrowserItem]
    let tags: TagSession

    @State private var showsPicker = false

    var body: some View {
        let itemRefs = items.map { TagSession.itemRef(for: $0, instanceID: tags.instanceID) }
        let assigned = tags.assignedTagStates(for: itemRefs)

        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.small) {
            HStack {
                Text("标签")
                    .font(FolioVisualStyle.TextRole.detail.font)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    showsPicker.toggle()
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("添加或编辑标签")
                .accessibilityIdentifier("inspectorAddTag")
                .popover(isPresented: $showsPicker, arrowEdge: .leading) {
                    TagPickerView(tags: tags, itemRefs: itemRefs) {
                        showsPicker = false
                    }
                }
            }

            if assigned.isEmpty {
                Text("无标签")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspectorTagsEmpty")
            } else {
                FlowTagChips(assigned: assigned) { tagID in
                    do {
                        try tags.toggleTag(tagID, for: itemRefs)
                    } catch {
                        tags.errorMessage = error.localizedDescription
                    }
                }
            }

            if let error = tags.errorMessage {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspectorTagsSection")
    }
}

private struct FlowTagChips: View {
    let assigned: [(tag: TagRecord, state: TagSelectionState)]
    let onToggle: (TagID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(assigned, id: \.tag.id) { entry in
                chip(entry.tag, state: entry.state)
            }
        }
    }

    private func chip(_ tag: TagRecord, state: TagSelectionState) -> some View {
        Button {
            onToggle(tag.id)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: state.symbolName)
                    .font(.caption2)
                    .foregroundStyle(tag.tint)
                    .accessibilityHidden(true)
                Text(tag.name)
                    .font(.caption)
                    .lineLimit(1)
                if state == .mixed {
                    Text("部分")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                tag.tint.opacity(state == .mixed ? 0.08 : 0.16),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        tag.tint.opacity(state == .mixed ? 0.55 : 0.4),
                        style: state == .mixed
                            ? StrokeStyle(lineWidth: 1, dash: [3, 2])
                            : StrokeStyle(lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(state == .mixed ? "点击为所有选中项添加「\(tag.name)」" : "点击从所有选中项移除「\(tag.name)」")
        .accessibilityLabel("标签 \(tag.name)")
        .accessibilityValue(state.accessibilityValue)
        .accessibilityIdentifier("inspectorTag.\(tag.id)")
    }
}
