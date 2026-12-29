import Foundation

struct BrowserTreemap {
    struct Entry: Identifiable {
        let item: BrowserItem
        let bytes: Int64?
        var id: BrowserItem.ID { item.id }
    }

    struct Tile: Identifiable {
        let entry: Entry
        let rect: CGRect
        var id: BrowserItem.ID { entry.id }
    }

    let summary: BrowserSizeSummary
    let entries: [Entry]

    init(items: [BrowserItem], sizes: DirectorySizes) {
        summary = BrowserSizeSummary(items: items, sizes: sizes)
        entries = items.map { item in
            Entry(item: item, bytes: sizes.logicalBytes(for: item))
        }.sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
    }

    /// Bisect along the longer axis, as close to half the weight as possible.
    /// Both sides use their own sums so a very small tail never divides by zero.
    func tiles(in size: CGSize) -> [Tile] {
        guard size.width > 0, size.height > 0 else { return [] }
        var result: [Tile] = []
        func split(_ group: ArraySlice<Entry>, _ rect: CGRect) {
            guard let first = group.first else { return }
            if group.count == 1 {
                result.append(Tile(entry: first, rect: rect))
                return
            }

            let total = group.reduce(0.0) { $0 + Double($1.bytes ?? 0) }
            var leading = 0.0
            var boundary = group.startIndex
            for index in group.indices.dropLast() {
                let next = leading + Double(group[index].bytes ?? 0)
                if index > group.startIndex, abs(next - total / 2) >= abs(leading - total / 2) { break }
                leading = next
                boundary = index + 1
            }
            let horizontal = rect.width >= rect.height
            let cut = (horizontal ? rect.width : rect.height) * (leading / total)
            let parts = rect.divided(atDistance: cut, from: horizontal ? .minXEdge : .minYEdge)
            split(group[..<boundary], parts.slice)
            split(group[boundary...], parts.remainder)
        }
        split(entries.prefix { ($0.bytes ?? 0) > 0 }, CGRect(origin: .zero, size: size))
        return result
    }
}
