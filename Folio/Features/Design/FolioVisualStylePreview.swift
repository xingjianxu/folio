import SwiftUI

struct FolioVisualStylePreview: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var previewBoundaries: FolioVisualStyle.Boundaries? = nil

    private var boundaries: FolioVisualStyle.Boundaries {
        previewBoundaries ?? .init(contrast: contrast, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
            text("示例文件", role: .title)
            FolioStyleDivider(boundaries: boundaries)
            row("Notes.md", detail: "Markdown · 2 KB")
            row("Photo 2.jpg", detail: "JPEG · 1.2 MB", isSelected: true)
            row("Report.pdf", detail: "PDF · 84 KB", isFocused: true)
        }
        .padding(FolioVisualStyle.Spacing.large)
        .frame(width: 360)
        .background(.background)
    }

    private func row(
        _ name: String,
        detail: String,
        isSelected: Bool = false,
        isFocused: Bool = false
    ) -> some View {
        HStack(spacing: FolioVisualStyle.Spacing.medium) {
            Image(systemName: "doc")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.small) {
                text(name, role: .body)
                text(detail, role: .detail)
            }

            Spacer(minLength: FolioVisualStyle.Spacing.medium)

            if isSelected {
                Image(systemName: FolioVisualStyle.selectionSymbol)
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            }
        }
        .padding(FolioVisualStyle.Spacing.medium)
        .accessibilityElement(children: .combine)
        .modifier(FolioSelectionStyle(
            isSelected: isSelected,
            isFocused: isFocused,
            boundaries: boundaries
        ))
    }

    private func text(_ text: String, role: FolioVisualStyle.TextRole) -> some View {
        Text(text)
            .font(role.font)
            .foregroundStyle(role.foreground)
    }
}

#Preview("浅色") {
    FolioVisualStylePreview()
        .environment(\.colorScheme, .light)
}

#Preview("深色") {
    FolioVisualStylePreview()
        .environment(\.colorScheme, .dark)
}

#Preview("增强对比度与减少透明度") {
    FolioVisualStylePreview(previewBoundaries: .init(contrast: .increased, reduceTransparency: true))
        .environment(\.colorScheme, .dark)
}
