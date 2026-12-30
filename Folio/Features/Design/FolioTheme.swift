import SwiftUI

/// A resolved appearance for the current window. System accessibility settings always win.
struct FolioTheme: Equatable {
    enum FileTabStyle {
        case integrated, floating
    }

    enum Bar: Equatable {
        case system, opaque

        var style: AnyShapeStyle {
            switch self {
            case .system: AnyShapeStyle(.bar)
            case .opaque: AnyShapeStyle(.background)
            }
        }
    }

    let scheme: ColorScheme?
    let accent: Color?
    let bar: Bar
    let fileTabStyle: FileTabStyle
    let font: Font
    let metadataFont: Font
    let fontDesign: Font.Design?
    var usesStandardMetadataFont: Bool {
        fontDesign == nil && listRows.listFontSize == CGFloat(FolioVisualStyle.defaultListFontSize)
    }
    let metadataScale: CGFloat
    let listRows: FolioRowMetrics
    let sidebarRows: FolioRowMetrics
    let alternatingRows: Bool
    let gridLines: Bool
    let reduceMotion: Bool
    let marksSelection: Bool

    func applyMotionPreference(to transaction: inout Transaction) {
        guard reduceMotion else { return }
        transaction.animation = nil
        transaction.disablesAnimations = true
    }

    static func accentColor(_ id: String) -> Color? {
        switch id {
        case "blue": .blue
        case "purple": .purple
        case "pink": .pink
        case "red": .red
        case "orange": .orange
        case "green": .green
        case "teal": .teal
        default: nil
        }
    }

    init(_ profile: SettingsProfile, reduceTransparency: Bool = false, reduceMotion: Bool = false,
         differentiateWithoutColor: Bool = false, contrast: ColorSchemeContrast = .standard) {
        marksSelection = differentiateWithoutColor || contrast == .increased
        scheme = switch profile[.appearance] {
        case .choice("light"): .light
        case .choice("dark"): .dark
        default: nil
        }
        if case let .choice(id) = profile[.accent] {
            accent = Self.accentColor(id)
        } else {
            accent = nil
        }
        bar = reduceTransparency ? .opaque : .system
        fileTabStyle = profile[.fileTabStyle] == .choice("floating") ? .floating : .integrated

        let design: Font.Design? = switch profile[.fontDesign] {
        case .choice("rounded"): .rounded
        case .choice("serif"): .serif
        case .choice("monospaced"): .monospaced
        default: nil
        }
        let size: CGFloat = switch profile[.fontSize] {
        case .integer(let points): CGFloat(points)
        default: CGFloat(FolioVisualStyle.defaultListFontSize)
        }
        font = .system(size: size, design: design)
        // Fit enlarged values into fixed metadata columns without shrinking below 10 pt.
        let metadataSize = max(10, size - 1)
        fontDesign = design
        metadataFont = .system(size: metadataSize, design: design).monospacedDigit()
        metadataScale = 10 / metadataSize

        listRows = FolioRowMetrics(profile, height: .rowHeight, spacing: .rowSpacing, listFontSize: size)
        sidebarRows = FolioRowMetrics(profile, height: .sidebarRowHeight, spacing: .sidebarRowSpacing)
        alternatingRows = profile[.alternatingRows] == .flag(true)
        gridLines = profile[.gridLines] == .flag(true)
        self.reduceMotion = reduceMotion || profile[.reduceMotion] == .flag(true)
    }
}

private struct FolioThemeKey: EnvironmentKey {
    static let defaultValue = FolioTheme(SettingsProfile())
}

extension EnvironmentValues {
    var folioTheme: FolioTheme {
        get { self[FolioThemeKey.self] }
        set { self[FolioThemeKey.self] = newValue }
    }
}

struct FolioThemeModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let theme = FolioTheme(SettingsStore.shared.active, reduceTransparency: reduceTransparency,
                               reduceMotion: reduceMotion, differentiateWithoutColor: differentiateWithoutColor,
                               contrast: contrast)
        content
            .font(FolioVisualStyle.TextRole.body.font)
            .environment(\.folioTheme, theme)
            .environment(\.folioRowMetrics, theme.sidebarRows)
            .preferredColorScheme(theme.scheme)
            .tint(theme.accent)
            .transaction { theme.applyMotionPreference(to: &$0) }
    }
}
