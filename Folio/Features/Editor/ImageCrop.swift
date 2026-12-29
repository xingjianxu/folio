import Foundation

/// Integral pixel edges in the displayed, EXIF-corrected image, origin at top left.
struct ImageCrop: Equatable, Sendable {
    private(set) var size: CGSize
    private(set) var rect: CGRect
    private(set) var turns = 0

    init(width: Int, height: Int) {
        size = CGSize(width: width, height: height)
        rect = CGRect(origin: .zero, size: size)
    }

    var changed: Bool { turns != 0 || rect.size != size }
    var dimensions: String { "\(Int(rect.width)) × \(Int(rect.height))" }

    mutating func rotateRight() {
        rect = CGRect(x: size.height - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
        size = CGSize(width: size.height, height: size.width)
        turns = (turns + 1) % 4
    }

    mutating func select(from start: CGPoint, to end: CGPoint) {
        func edges(_ a: CGFloat, _ b: CGFloat, limit: CGFloat) -> (CGFloat, CGFloat) {
            let lower = min(max(0, min(a, b).rounded()), limit - 1)
            let upper = max(lower + 1, min(limit, max(a, b).rounded()))
            return (lower, upper - lower)
        }
        let (x, width) = edges(start.x, end.x, limit: size.width)
        let (y, height) = edges(start.y, end.y, limit: size.height)
        rect = CGRect(x: x, y: y, width: width, height: height)
    }

    mutating func move(by delta: CGSize) {
        rect.origin.x = min(size.width - rect.width, max(0, rect.minX + delta.width.rounded()))
        rect.origin.y = min(size.height - rect.height, max(0, rect.minY + delta.height.rounded()))
    }
}
