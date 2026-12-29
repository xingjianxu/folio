import SwiftUI
import XCTest
@testable import Folio

final class FolioRowMetricsTests: XCTestCase {
    @MainActor
    func testListFileIconsFollowFontAndRespectZoomedRowHeight() throws {
        let store = SettingsStore(url: nil)
        let sidebar = FolioTheme(store.active).sidebarRows
        try store.update([.fontSize: .integer(12)])
        let small = FolioTheme(store.active).listRows
        XCTAssertEqual(small.fileIconSize, 14.4, accuracy: 0.001)
        XCTAssertEqual(small.zoom(by: 3).fileIconSize, small.fileIconSize)

        try store.update([.fontSize: .integer(24)])
        let large = FolioTheme(store.active)
        XCTAssertEqual(large.listRows.fileIconSize, 20)
        XCTAssertEqual(large.listRows.zoom(by: 1).fileIconSize, 24)
        XCTAssertEqual(large.listRows.zoom(by: 3).fileIconSize, 28.8, accuracy: 0.001)
        XCTAssertEqual(large.sidebarRows, sidebar)
    }

    func testIconFitsRowAndIgnoresSpacing() {
        for height in 20...96 {
            let rows = FolioRowMetrics(rowHeight: CGFloat(height), spacing: 0)
            XCTAssertLessThanOrEqual(rows.fileIconSize, rows.rowHeight - 3)
            XCTAssertEqual(rows.iconSize, FolioRowMetrics(rowHeight: rows.rowHeight, spacing: 32).iconSize)
        }
        XCTAssertEqual(EnvironmentValues().folioRowMetrics, .init(rowHeight: 26, spacing: 8))
    }

    @MainActor
    func testSampleRowsFollowInjectedMetrics() throws {
        for height: CGFloat in [20, 28, 32, 36] {
            try capture("T004-\(height)", metrics: .init(rowHeight: height, spacing: 12))
        }
    }

    @MainActor
    private func capture(_ name: String, metrics: FolioRowMetrics) throws {
        let renderer = ImageRenderer(content: SampleRows()
            .environment(\.folioRowMetrics, metrics)
            .environment(\.colorScheme, .light))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.width, SampleRows.width)
        XCTAssertEqual(image.size.height, 3 * metrics.rowHeight + 2 * SampleRows.padding)

        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private struct SampleRows: View {
        static let width: CGFloat = 216
        static let padding = FolioVisualStyle.Spacing.small

        var body: some View {
            let boundaries = FolioVisualStyle.Boundaries(contrast: .increased, reduceTransparency: true)

            VStack(spacing: 0) {
                FolioDensityLabel(title: "示例文件", systemImage: "folder")
                FolioDensityLabel(title: "Illustration Print Production Artwork.jpeg", systemImage: "photo")
                    .modifier(FolioSelectionStyle(isSelected: false, isFocused: true, boundaries: boundaries))
                FolioDensityLabel(title: "Report.pdf", systemImage: "doc")
            }
            .padding(Self.padding)
            .frame(width: Self.width)
            .background(.background)
        }
    }
}
