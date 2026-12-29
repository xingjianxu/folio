import SwiftUI
import XCTest
@testable import Folio

final class FolioVisualStyleTests: XCTestCase {
    @MainActor
    func testStandardBoundariesInLightAndDarkAppearances() throws {
        let boundaries = FolioVisualStyle.Boundaries(contrast: .standard, reduceTransparency: false)
        XCTAssertEqual(boundaries.dividerWidth, 1)
        XCTAssertEqual(boundaries.focusWidth, 2)
        XCTAssertTrue(boundaries.usesSelectionTint)

        try capture("T003-light", scheme: .light, boundaries: boundaries)
        try capture("T003-dark", scheme: .dark, boundaries: boundaries)
    }

    @MainActor
    func testAccessibilityPreferencesKeepVisibleBoundaries() throws {
        let increasedContrast = FolioVisualStyle.Boundaries(contrast: .increased, reduceTransparency: false)
        XCTAssertEqual(increasedContrast.dividerWidth, 2)
        XCTAssertEqual(increasedContrast.focusWidth, 3)
        XCTAssertTrue(increasedContrast.usesSelectionTint)

        let reducedTransparency = FolioVisualStyle.Boundaries(contrast: .standard, reduceTransparency: true)
        XCTAssertEqual(reducedTransparency.dividerWidth, 2)
        XCTAssertEqual(reducedTransparency.focusWidth, 3)
        XCTAssertFalse(reducedTransparency.usesSelectionTint)

        try capture("T003-increased-contrast", scheme: .light, boundaries: increasedContrast)
        try capture("T003-reduced-transparency", scheme: .dark, boundaries: reducedTransparency)
    }

    @MainActor
    private func capture(
        _ name: String,
        scheme: ColorScheme,
        boundaries: FolioVisualStyle.Boundaries
    ) throws {
        let renderer = ImageRenderer(content: FolioVisualStylePreview(previewBoundaries: boundaries)
            .environment(\.colorScheme, scheme))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.width, 360)
        XCTAssertGreaterThan(image.size.height, 0)

        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
