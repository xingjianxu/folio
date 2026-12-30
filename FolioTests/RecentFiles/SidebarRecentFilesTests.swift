import SwiftUI
import XCTest
@testable import Folio

final class SidebarRecentFilesTests: XCTestCase {
    @MainActor
    func testViewAllAlignsIconCenterAndTitleWithFileRow() throws {
        let settings = [FolioTheme(SettingsProfile()).sidebarRows,
                        FolioRowMetrics(rowHeight: 20, spacing: 0),
                        FolioRowMetrics(rowHeight: 36, spacing: 12)]
        for metrics in settings {
            // Use the same first glyph so its side bearing cannot shift the measured text edge.
            let rows = VStack(spacing: 0) {
                FolioDensityLabel(title: Text("查看全部"), fileIcon: Image(systemName: "doc"))
                SidebarRecentFiles.ViewAllLabel()
            }
            .frame(width: 180)
            .environment(\.folioRowMetrics, metrics)
            let renderer = ImageRenderer(content: rows)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let rowHeight = bitmap.pixelsHigh / 2
            let gapMidpoint = FolioVisualStyle.Spacing.small + metrics.fileIconSize + metrics.spacing / 2
            let splitX = Int(gapMidpoint * renderer.scale)

            func positions(top: Int) throws -> (iconCenter: CGFloat, textStart: Int) {
                let columns = (0..<bitmap.pixelsWide).filter { x in
                    (top..<top + rowHeight).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
                }
                let icon = columns.prefix { $0 < splitX }
                let center = try CGFloat(XCTUnwrap(icon.first) + XCTUnwrap(icon.last)) / 2
                return (center, try XCTUnwrap(columns.first { $0 >= splitX }))
            }

            let file = try positions(top: 0)
            let all = try positions(top: rowHeight)
            XCTAssertEqual(all.iconCenter, file.iconCenter, accuracy: 1, "\(metrics)")
            XCTAssertEqual(all.textStart, file.textStart, "\(metrics)")
        }
    }
}
