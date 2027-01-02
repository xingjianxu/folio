import SwiftUI

struct FolioRowMetrics: Equatable {
    static let defaultFileIconSize = FolioRowMetrics(SettingsProfile(), height: .rowHeight, spacing: .rowSpacing).fileIconSize

    let rowHeight: CGFloat
    let spacing: CGFloat
    let listFontSize: CGFloat?

    // Scale symbols with the row, leaving room above and below small icons.
    var iconSize: CGFloat { min(rowHeight - 6, 9 + rowHeight / 4, 18) }

    var fileIconSize: CGFloat {
        // File lists follow the text, capped by the current (possibly zoomed) row.
        if let listFontSize { return min(listFontSize * 1.2, rowHeight) }

        // Keep sidebar and standalone icons sized for the artwork's transparent edges.
        return iconSize + 3
    }

    init(rowHeight: CGFloat, spacing: CGFloat, listFontSize: CGFloat? = nil) {
        self.rowHeight = rowHeight
        self.spacing = spacing
        self.listFontSize = listFontSize
    }

    init(_ profile: SettingsProfile, height: SettingKey, spacing: SettingKey, listFontSize: CGFloat? = nil) {
        guard case let .integer(points) = profile[height], case let .integer(gap) = profile[spacing] else {
            preconditionFailure("Row dimensions require integer settings")
        }
        self.init(rowHeight: CGFloat(points), spacing: CGFloat(gap), listFontSize: listFontSize)
    }
}

private struct FolioRowMetricsKey: EnvironmentKey {
    static let defaultValue = FolioRowMetrics(SettingsProfile(), height: .sidebarRowHeight, spacing: .sidebarRowSpacing)
}

extension EnvironmentValues {
    var folioRowMetrics: FolioRowMetrics {
        get { self[FolioRowMetricsKey.self] }
        set { self[FolioRowMetricsKey.self] = newValue }
    }
}

struct FolioDensityLabel<Title: View, Icon: View>: View {
    let title: Title
    @ViewBuilder let icon: () -> Icon

    @Environment(\.folioTheme) private var theme
    @Environment(\.folioRowMetrics) private var metrics

    var body: some View {
        HStack(spacing: metrics.spacing) {
            icon().accessibilityHidden(true)
            title
                .font(theme.font)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, FolioVisualStyle.Spacing.small)
        .frame(maxWidth: .infinity, minHeight: metrics.rowHeight, alignment: .leading)
    }
}

struct FolioRowIcon: View {
    let image: Image
    let isFile: Bool
    var dimmed: Bool = false

    @Environment(\.folioRowMetrics) private var metrics

    var body: some View {
        image.fileIconSize(isFile ? metrics.fileIconSize : metrics.iconSize)
            .foregroundStyle(isFile || dimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
    }
}

extension FolioDensityLabel where Icon == FolioRowIcon {
    init(title: Title, fileIcon: Image) {
        self.init(title: title) { FolioRowIcon(image: fileIcon, isFile: true) }
    }

    init(title: String, systemImage: String, dimmed: Bool = false) where Title == Text {
        let label = dimmed ? Text(title).foregroundStyle(.secondary) : Text(title)
        self.init(title: label) {
            FolioRowIcon(image: Image(systemName: systemImage), isFile: false, dimmed: dimmed)
        }
    }
}
