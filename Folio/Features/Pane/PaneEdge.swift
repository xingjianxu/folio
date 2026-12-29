import Foundation

enum PaneEdge: CaseIterable {
    case left, right, top, bottom

    var axis: PaneAxis { self == .left || self == .right ? .horizontal : .vertical }
    var isFirst: Bool { self == .left || self == .top }

    /// Coordinates start at the top left. Leave the center free to cancel
    /// and choose the closer edge when the pointer enters a corner.
    static func nearest(to point: CGPoint, in bounds: CGRect) -> Self? {
        guard bounds.contains(point) else { return nil }
        let distances: [(Self, CGFloat)] = [
            (.left, point.x - bounds.minX), (.right, bounds.maxX - point.x),
            (.top, point.y - bounds.minY), (.bottom, bounds.maxY - point.y)
        ]
        return distances
            .filter { edge, distance in distance <= min(56, edge.axis.length(of: bounds.size) / 4) }
            .min { $0.1 < $1.1 }?.0
    }
}
