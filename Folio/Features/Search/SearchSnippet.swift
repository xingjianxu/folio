import Foundation

struct SearchSnippetPart: Equatable {
    let text: String
    let highlighted: Bool
}

extension FolioSearchSnippet {
    var parts: [SearchSnippetPart] {
        let bytes = Array(text.utf8)
        let ranges = highlights.compactMap { marker -> Range<Int>? in
            let start = Int(marker.byteStart)
            let end = Int(marker.byteEnd)
            guard start < end, end <= bytes.count,
                  String(bytes: bytes[start..<end], encoding: .utf8) != nil else { return nil }
            return start..<end
        }.sorted { $0.lowerBound < $1.lowerBound }

        var merged: [Range<Int>] = []
        for range in ranges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }

        var parts: [SearchSnippetPart] = []
        var position = 0
        for range in merged {
            if position < range.lowerBound {
                parts.append(.init(text: String(decoding: bytes[position..<range.lowerBound], as: UTF8.self),
                                   highlighted: false))
            }
            parts.append(.init(text: String(decoding: bytes[range], as: UTF8.self), highlighted: true))
            position = range.upperBound
        }
        if position < bytes.count {
            parts.append(.init(text: String(decoding: bytes[position...], as: UTF8.self), highlighted: false))
        }
        return parts
    }
}
