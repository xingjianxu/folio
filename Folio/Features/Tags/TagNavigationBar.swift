import SwiftUI

/// Lightweight banner shown when `#tag` navigation is active or after a drop-to-tag action.
/// Never alters the underlying directory or source files.
struct TagNavigationBar: View {
    let tags: TagSession
    let matchCount: Int

    var body: some View {
        if let filter = tags.activeFilter, let tag = tags.tag(id: filter.tagID) {
            HStack(spacing: FolioVisualStyle.Spacing.small) {
                HStack(spacing: 5) {
                    Text("#")
                        .fontWeight(.semibold)
                        .foregroundStyle(tag.tint)
                    Circle()
                        .fill(tag.tint)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Image(systemName: tag.symbolName)
                        .font(.caption)
                        .foregroundStyle(tag.tint)
                        .accessibilityHidden(true)
                    Text(tag.name)
                        .fontWeight(.medium)
                }
                .accessibilityIdentifier("activeTagTitle")

                Text("匹配 \(matchCount) 项")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("activeTagCount")

                if tags.hasChildren(tag.id) {
                    Toggle("包含子标签", isOn: Binding(
                        get: { filter.includeDescendants },
                        set: { _ in tags.toggleIncludeDescendants() }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .accessibilityIdentifier("toggleIncludeDescendants")
                }

                Spacer()

                if let status = tags.statusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Button("清除", systemImage: "xmark.circle.fill") {
                    tags.clearFilter()
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .accessibilityIdentifier("clearTagFilter")
            }
            .padding(.horizontal, FolioVisualStyle.Spacing.medium)
            .padding(.vertical, 6)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tagNavigationBar")
        }
    }
}
