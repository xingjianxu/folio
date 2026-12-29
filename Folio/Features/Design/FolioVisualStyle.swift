import SwiftUI

enum FolioVisualStyle {
    static let defaultFontSize = 14
    static let defaultListFontSize = 13

    enum TextRole {
        case title
        case body
        case detail

        var font: Font {
            switch self {
            case .title: .headline
            case .body: .system(size: CGFloat(defaultFontSize))
            case .detail: .footnote
            }
        }

        var foreground: Color {
            switch self {
            case .title, .body: .primary
            case .detail: .secondary
            }
        }
    }

    enum Spacing {
        static let small: CGFloat = 4
        static let medium: CGFloat = 8
        static let large: CGFloat = 16
    }

    struct Boundaries {
        init(contrast: ColorSchemeContrast, reduceTransparency: Bool) {
            isEmphasized = contrast == .increased || reduceTransparency
            usesSelectionTint = !reduceTransparency
        }

        private let isEmphasized: Bool
        let usesSelectionTint: Bool

        var dividerColor: Color { isEmphasized ? .primary : .secondary.opacity(0.4) }
        var dividerWidth: CGFloat { isEmphasized ? 2 : 1 }
        var focusWidth: CGFloat { isEmphasized ? 3 : 2 }
    }

    static let selectionSymbol = "checkmark.circle.fill"
}

struct FolioStyleDivider: View {
    let boundaries: FolioVisualStyle.Boundaries

    var body: some View {
        Rectangle()
            .fill(boundaries.dividerColor)
            .frame(height: boundaries.dividerWidth)
            .accessibilityHidden(true)
    }
}

struct FolioSelectionStyle: ViewModifier {
    let isSelected: Bool
    let isFocused: Bool
    let boundaries: FolioVisualStyle.Boundaries

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: FolioVisualStyle.Spacing.small)

        content
            .background {
                if isSelected && boundaries.usesSelectionTint {
                    shape.fill(Color.accentColor.opacity(0.16))
                }
            }
            .overlay {
                if isFocused {
                    shape.strokeBorder(Color.primary, lineWidth: boundaries.focusWidth)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Draw between columns without changing their widths or hit targets.
struct FolioColumnRule: ViewModifier {
    let enabled: Bool
    let height: CGFloat?

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            if enabled {
                Rectangle()
                    .fill(.separator)
                    .frame(width: 1, height: height)
                    .offset(x: -FolioVisualStyle.Spacing.small)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
    }
}
