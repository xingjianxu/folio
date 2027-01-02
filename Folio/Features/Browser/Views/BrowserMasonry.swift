import SwiftUI

/// Only pages containing measured, non-square thumbnails need individual frames.
/// Other pages, including unloaded directory ranges, use arithmetic placeholders.
struct MasonryLayout {
    struct Measurement: Equatable {
        let id: BrowserItem.ID
        let modified: Date?
        let bytes: Int64?
        let ratio: CGFloat

        init(_ item: BrowserItem, width: Int, height: Int) {
            id = item.id
            modified = item.modifiedAt
            bytes = item.byteCount
            // Bound extreme panoramas and strips. Images still scale to fit.
            ratio = width > 0 && height > 0 ? min(3, max(1 / 3, CGFloat(height) / CGFloat(width))) : 1
        }

        func matches(_ item: BrowserItem) -> Bool {
            id == item.id && modified == item.modifiedAt && bytes == item.byteCount
        }
    }

    let grid: BrowserGridLayout
    let total: Int
    let caption: CGFloat
    private var pages: [Int: [CGRect]] = [:]
    private var tops: [CGFloat] = [0]

    private var step: CGFloat { grid.edge + caption + BrowserGridLayout.gap }
    var height: CGFloat { tops.last ?? 0 }

    init(grid: BrowserGridLayout, total: Int, flat: Bool, ratios: [Int: CGFloat]) {
        self.grid = grid
        self.total = total
        caption = flat ? 48 : 30
        let measured = Set(ratios.keys.map(DirectoryWindow.start))
        for start in stride(from: 0, to: total, by: DirectoryWindow.size) {
            let count = min(DirectoryWindow.size, total - start)
            guard measured.contains(start) else {
                tops.append(height + CGFloat((count + grid.count - 1) / grid.count) * step)
                continue
            }
            var columns = Array(repeating: height, count: grid.count)
            var tiles: [CGRect] = []
            for index in start..<(start + count) {
                let column = columns.indices.min { columns[$0] < columns[$1] } ?? 0
                let tile = frame(column: column, y: columns[column], ratio: ratios[index] ?? 1)
                tiles.append(tile)
                columns[column] = tile.maxY + BrowserGridLayout.gap
            }
            pages[start] = tiles
            tops.append(columns.max() ?? height)
        }
    }

    private func frame(column: Int, y: CGFloat, ratio: CGFloat) -> CGRect {
        let width = grid.edge + 12
        return CGRect(x: CGFloat(column) * (width + BrowserGridLayout.gap), y: y,
                      width: width, height: grid.edge * ratio + caption)
    }

    subscript(index: Int) -> CGRect {
        let start = DirectoryWindow.start(index)
        let local = index - start
        if let frames = pages[start] { return frames[local] }
        return frame(column: local % grid.count,
                     y: tops[start / DirectoryWindow.size] + CGFloat(local / grid.count) * step, ratio: 1)
    }

    func visibleRows(offset: CGFloat, viewport: CGFloat) -> Range<Int> {
        // The shortest column's top never decreases, even though bottoms can.
        var lower = 0
        var upper = total
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if self[mid].minY + grid.edge * 3 + caption <= offset { lower = mid + 1 }
            else { upper = mid }
        }
        while lower < total, self[lower].maxY <= offset { lower += 1 }
        upper = lower
        while upper < total, self[upper].minY < offset + viewport { upper += 1 }
        return lower..<upper
    }
}

struct MasonryTile {
    let height: CGFloat
    let imageHeight: CGFloat
    let nearby: Bool
    let measure: (MasonryLayout.Measurement) -> Void
}

@MainActor
final class MasonryLayoutCache {
    private var lastGrid: BrowserGridLayout?
    private var lastTotal = -1
    private var lastFlat = false
    private var lastContentID: AnyHashable?
    private var lastMeasurementRevision: UInt64 = 0
    private var lastRatios: [Int: CGFloat] = [:]
    private var lastLayout: MasonryLayout?
    #if DEBUG
    private(set) var buildCount = 0
    #endif

    func layout(
        grid: BrowserGridLayout,
        total: Int,
        flat: Bool,
        contentID: AnyHashable?,
        measurementRevision: UInt64,
        measurements: [Int: MasonryLayout.Measurement],
        item: (Int) -> BrowserItem?
    ) -> MasonryLayout {
        if let cached = lastLayout,
           lastGrid == grid,
           lastTotal == total,
           lastFlat == flat,
           lastMeasurementRevision == measurementRevision,
           let contentID,
           lastContentID == contentID {
            return cached
        }
        var ratios: [Int: CGFloat] = [:]
        ratios.reserveCapacity(measurements.count)
        for (index, measurement) in measurements where index < total {
            if let current = item(index), !measurement.matches(current) { continue }
            ratios[index] = measurement.ratio
        }
        if let cached = lastLayout,
           lastGrid == grid,
           lastTotal == total,
           lastFlat == flat,
           lastRatios == ratios {
            lastContentID = contentID
            lastMeasurementRevision = measurementRevision
            return cached
        }
        let built = MasonryLayout(grid: grid, total: total, flat: flat, ratios: ratios)
        #if DEBUG
        buildCount += 1
        #endif
        lastGrid = grid
        lastTotal = total
        lastFlat = flat
        lastContentID = contentID
        lastMeasurementRevision = measurementRevision
        lastRatios = ratios
        lastLayout = built
        return built
    }
}

struct BrowserMasonry<Cell: View>: View {
    let grid: BrowserGridLayout
    let total: Int
    var flat = false
    var contentID: AnyHashable? = nil
    var anchor: Int?
    var reveal: Int?
    let item: (Int) -> BrowserItem?
    var report: (Range<Int>) -> Void = { _ in }
    @ViewBuilder let cell: (Int, BrowserItem, MasonryTile) -> Cell

    @State private var measurements: [Int: MasonryLayout.Measurement] = [:]
    @State private var measurementRevision: UInt64 = 0
    @State private var layoutCache = MasonryLayoutCache()
    @State private var visible = 0..<0
    @State private var target: Int?

    private enum Marker { case anchor }

    var body: some View {
        let plan = layoutCache.layout(
            grid: grid,
            total: total,
            flat: flat,
            contentID: contentID,
            measurementRevision: measurementRevision,
            measurements: measurements,
            item: item
        )
        let range = visible.clamped(to: 0..<total)
        let nearby = max(0, range.lowerBound - grid.count)..<min(total, range.upperBound + grid.count)
        GeometryReader { bounds in
            let viewport = bounds.size.height
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        if let target, (0..<total).contains(target) {
                            // The target may be outside the materialized rows after
                            // resizing. Keep a lightweight scroll destination there.
                            let rect = plan[target]
                            VStack(spacing: 0) {
                                Color.clear.frame(height: rect.minY)
                                Color.clear.frame(height: rect.height).id(Marker.anchor)
                            }
                            .allowsHitTesting(false)
                        }
                        ForEach(nearby, id: \.self) { index in
                            let rect = plan[index]
                            Group {
                                if let current = item(index) {
                                    let tile = MasonryTile(height: rect.height, imageHeight: rect.height - plan.caption,
                                                           nearby: !range.contains(index)) { size in
                                        let value = size.ratio == 1 ? nil : size
                                        if measurements[index] != value {
                                            measurements[index] = value
                                            measurementRevision &+= 1
                                        }
                                    }
                                    cell(index, current, tile)
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: plan.height)
                    .onGeometryChange(for: Range<Int>.self) { geometry in
                        plan.visibleRows(offset: -geometry.frame(in: .scrollView).minY, viewport: viewport)
                    } action: { rows in
                        visible = rows
                        report(rows)
                    }
                    .padding(BrowserGridLayout.inset)
                }
                .onChange(of: grid, initial: true) {
                    target = reveal ?? anchor ?? range.first
                }
                .onChange(of: reveal) {
                    if let reveal { target = reveal }
                }
                .onChange(of: target.flatMap { (0..<total).contains($0) ? plan[$0] : nil }) {
                    if target != nil { proxy.scrollTo(Marker.anchor, anchor: .center) }
                }
            }
        }
    }
}

struct MasonryThumbnail: View {
    let item: BrowserItem
    let browser: BrowserState
    let tile: MasonryTile

    @Environment(\.displayScale) private var scale
    @State private var result: (Request, CGImage)?

    private struct Request: Equatable {
        let id: BrowserItem.ID
        let modified: Date?
        let bytes: Int64?
        let contextID: ObjectIdentifier?
        let scale: CGFloat
    }

    var body: some View {
        let context = browser.localFiles?.context
        let readable = item.kind == .file && item.resource?.capabilities.read == true && context != nil
        let request = Request(id: item.id, modified: item.modifiedAt, bytes: item.byteCount,
                              contextID: readable ? context.map(ObjectIdentifier.init) : nil, scale: scale)
        Group {
            if let result, result.0 == request {
                Image(result.1, scale: scale, label: Text(item.name)).resizable().scaledToFit()
            } else {
                placeholder
            }
        }
        .task(id: request) {
            guard readable, let context, let resource = item.resource else { return }
            let image = try? await LocalThumbnails.shared.image(
                for: resource.id, context: context, points: 256, displayScale: scale,
                priority: tile.nearby ? .nearby : .visible
            )
            guard !Task.isCancelled else { return }
            result = image.map { (request, $0) }
            if let image { tile.measure(.init(item, width: image.width, height: image.height)) }
        }
    }

    private var placeholder: some View {
        Image(item: item)
            .resizable().scaledToFit()
            .foregroundStyle(.secondary)
            .frame(maxWidth: 48, maxHeight: 48)
    }
}
