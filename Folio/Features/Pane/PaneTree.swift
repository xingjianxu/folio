import Foundation

enum PaneAxis: String, Codable {
    case horizontal, vertical

    func length(of size: CGSize) -> CGFloat {
        self == .horizontal ? size.width : size.height
    }
}

struct PaneDivider: Identifiable, Codable {
    enum Side: String, Codable { case first, second }

    struct SizeLock: Codable {
        let side: Side
        let length: CGFloat
    }

    // Drag gestures are local to this instance of the tree.
    private enum CodingKeys: CodingKey { case axis, ratio, sizeLock }
    let id = UUID()
    let axis: PaneAxis
    var ratio: CGFloat
    private(set) var sizeLock: SizeLock?

    init(axis: PaneAxis, ratio: CGFloat = 0.5) {
        self.axis = axis
        self.ratio = ratio > 0 && ratio < 1 ? ratio : 0.5
    }

    func freshCopy() -> Self {
        var copy = Self(axis: axis, ratio: ratio)
        copy.sizeLock = sizeLock
        return copy
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(axis: fields.decode(PaneAxis.self, forKey: .axis),
                      ratio: fields.decode(CGFloat.self, forKey: .ratio))
        if let lock = try fields.decodeIfPresent(SizeLock.self, forKey: .sizeLock),
           lock.length.isFinite, lock.length > 0 {
            sizeLock = lock
        }
    }

    func length(available: CGFloat, first: CGSize, second: CGSize) -> CGFloat {
        guard available.isFinite, available > 0 else { return 0 }
        let lower = axis.length(of: first)
        let upper = available - axis.length(of: second)
        guard lower <= upper else { return max(0, available / 2) }
        let requested: CGFloat
        if let lock = sizeLock {
            requested = lock.side == .first ? lock.length : available - lock.length
        } else {
            requested = available * ratio
        }
        return min(max(requested, lower), upper)
    }

    mutating func setLock(_ side: Side?, available: CGFloat, first: CGSize, second: CGSize) {
        let current = length(available: available, first: first, second: second)
        guard current > 0, current < available else { return }
        // Unlock at the visible position, even after a window resize.
        ratio = current / available
        sizeLock = side.map { SizeLock(side: $0, length: $0 == .first ? current : available - current) }
    }
}

/// The same nonempty tree holds live panes or their window snapshots.
indirect enum PaneTree<Leaf> {
    case leaf(Leaf)
    case split(PaneDivider, first: Self, second: Self)

    var firstLeaf: Leaf {
        switch self {
        case let .leaf(leaf): leaf
        case let .split(_, first, _): first.firstLeaf
        }
    }

    var leaves: [Leaf] {
        var result = [Leaf]()
        func visit(_ node: Self) {
            switch node {
            case let .leaf(leaf): result.append(leaf)
            case let .split(_, first, second):
                visit(first)
                visit(second)
            }
        }
        visit(self)
        return result
    }

    func map<T>(freshDividers: Bool = false, _ transform: (Leaf) -> T) -> PaneTree<T> {
        switch self {
        case let .leaf(leaf): .leaf(transform(leaf))
        case let .split(divider, first, second):
            .split(freshDividers ? divider.freshCopy() : divider,
                   first: first.map(freshDividers: freshDividers, transform),
                   second: second.map(freshDividers: freshDividers, transform))
        }
    }
}

extension PaneTree: Codable where Leaf: Codable {}

extension PaneTree {
    /// Keep the complete tree as the return address for floating tools.
    /// A missing sibling occupies no space and has no visible divider.
    func keeping(_ include: (Leaf) -> Bool) -> Self? {
        switch self {
        case let .leaf(leaf): return include(leaf) ? self : nil
        case let .split(divider, first, second):
            let a = first.keeping(include)
            let b = second.keeping(include)
            guard let a, let b else { return a ?? b }
            return .split(divider, first: a, second: b)
        }
    }
}

extension PaneTree where Leaf == PaneLeaf {
    var docked: Self? { keeping { $0.floatingTool == nil } }

    var minimumSize: CGSize {
        switch self {
        case .leaf: return CGSize(width: 170, height: 120)
        case let .split(divider, first, second):
            let a = first.minimumSize
            let b = second.minimumSize
            switch divider.axis {
            case .horizontal: return CGSize(width: a.width + 1 + b.width, height: max(a.height, b.height))
            case .vertical: return CGSize(width: max(a.width, b.width), height: a.height + 1 + b.height)
            }
        }
    }

    /// Removing a child promotes its entire sibling, including any nested splits.
    func replacing(_ id: UUID, with node: Self?) -> Self? {
        switch self {
        case let .leaf(leaf): return id == leaf.id ? node : self
        case let .split(divider, first, second):
            guard let a = first.replacing(id, with: node) else { return second }
            guard let b = second.replacing(id, with: node) else { return first }
            return .split(divider, first: a, second: b)
        }
    }

    @discardableResult
    mutating func updateDivider(_ id: UUID, _ update: (inout PaneDivider, CGSize, CGSize) -> Void) -> Bool {
        guard case .split(var divider, var first, var second) = self else { return false }
        if divider.id == id {
            guard let a = first.docked, let b = second.docked else { return false }
            update(&divider, a.minimumSize, b.minimumSize)
        } else if !first.updateDivider(id, update) && !second.updateDivider(id, update) {
            return false
        }
        self = .split(divider, first: first, second: second)
        return true
    }
}
