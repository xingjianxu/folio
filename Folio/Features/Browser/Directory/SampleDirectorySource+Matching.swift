import Foundation

extension SampleDirectorySource {
    func match(_ query: String, in item: BrowserItem) -> [Range<String.Index>]? {
        NameMatcher.match(query, in: item.name)
    }
}

enum NameMatcher {
    static func match(_ query: String, in name: String, caseSensitive: Bool = false) -> [Range<String.Index>]? {
        guard !query.isEmpty else { return [] }
        let options: String.CompareOptions = caseSensitive ? [.diacriticInsensitive] : [.caseInsensitive, .diacriticInsensitive]
        func fold(_ value: String) -> String { value.folding(options: options, locale: nil) }
        // Prefer a contiguous name match over an earlier, scattered one.
        if let range = name.range(of: query, options: options),
           name.indices.contains(range.lowerBound),
           range.upperBound == name.endIndex || name.indices.contains(range.upperBound) {
            return [range]
        }

        var remaining = fold(query)[...]
        var ranges: [Range<String.Index>] = []
        // Only advance in whole source characters, even when matching several pinyin letters.
        for index in name.indices {
            let character = String(name[index])
            let literal = fold(character)
            if !literal.isEmpty && remaining.hasPrefix(literal) {
                remaining = remaining.dropFirst(literal.count)
            } else if character.unicodeScalars.first?.properties.isIdeographic == true,
                      let pinyin = character.applyingTransform(.mandarinToLatin, reverse: false) {
                var syllable = fold(pinyin)
                // A keyboard often uses v for ü, which folds to u in lǚ.
                if syllable == "lu" && remaining.hasPrefix("lv") { syllable = "lv" }
                let prefix = remaining.commonPrefix(with: syllable)
                guard !prefix.isEmpty else { continue }
                remaining = remaining.dropFirst(prefix.count)
            } else {
                continue
            }

            let end = name.index(after: index)
            if let last = ranges.last, last.upperBound == index {
                ranges[ranges.count - 1] = last.lowerBound..<end
            } else {
                ranges.append(index..<end)
            }
            if remaining.isEmpty { return ranges }
        }
        return nil
    }
}
