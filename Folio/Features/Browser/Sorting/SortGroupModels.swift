import Foundation

// MARK: - Sort Specification

enum SortDirection: String, Codable, Hashable, CaseIterable, Sendable {
    case asc
    case desc

    var reversed: SortDirection {
        self == .asc ? .desc : .asc
    }

    var title: String {
        self == .asc ? "升序" : "降序"
    }

    var symbol: String {
        self == .asc ? "arrow.up" : "arrow.down"
    }

    func apply(_ result: ComparisonResult) -> ComparisonResult {
        guard self == .desc else { return result }
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }
}

enum NullPlacement: String, Codable, Hashable, CaseIterable, Sendable {
    case first
    case last

    var title: String {
        switch self {
        case .first: "空值置顶"
        case .last: "空值置底"
        }
    }

    var shortTitle: String {
        switch self {
        case .first: "置顶"
        case .last: "置底"
        }
    }
}

enum DirectoryPlacement: String, Codable, Hashable, CaseIterable, Sendable {
    case foldersFirst
    case foldersLast
    case mixed

    var title: String {
        switch self {
        case .foldersFirst: "文件夹置顶"
        case .foldersLast: "文件夹置底"
        case .mixed: "混合排列"
        }
    }

    var next: DirectoryPlacement {
        switch self {
        case .foldersFirst: .foldersLast
        case .foldersLast: .mixed
        case .mixed: .foldersFirst
        }
    }
}

enum NameSortMode: String, Codable, Hashable, CaseIterable, Sendable {
    case natural
    case pinyin
    case lexicographical

    var title: String {
        switch self {
        case .natural: "自然序"
        case .pinyin: "拼音"
        case .lexicographical: "字典序"
        }
    }
}

enum ExtensionMode: String, Codable, Hashable, CaseIterable, Sendable {
    case include
    case exclude
    case secondary

    var title: String {
        switch self {
        case .include: "包含扩展名"
        case .exclude: "忽略扩展名"
        case .secondary: "扩展名次级"
        }
    }
}

enum SortAttributeValue: Codable, Hashable, Sendable {
    case text(String)
    case number(Double)
    case rating(UInt8)
    case progress(Double)
    case boolean(Bool)
    case date(Date)
    case url(String)
    case color(String)

    fileprivate var typeRank: Int {
        switch self {
        case .rating: 0
        case .number: 1
        case .progress: 2
        case .date: 3
        case .boolean: 4
        case .text: 5
        case .url: 6
        case .color: 7
        }
    }

    fileprivate func toGroupKeyValue() -> GroupKeyValue {
        switch self {
        case let .text(s): .text(s)
        case let .number(n): n.isFinite ? .number(n == 0 ? 0 : n) : .null
        case let .progress(p): p.isFinite ? .progress(p == 0 ? 0 : p) : .null
        case let .rating(r): .rating(r)
        case let .boolean(b): .boolean(b)
        case let .date(d): .date(SortGroupFormatting.utcDateString(for: d))
        case let .url(u): .url(u)
        case let .color(c): .color(c)
        }
    }
}

enum SortKey: Codable, Hashable, Sendable {
    case name(mode: NameSortMode = .natural, extensionMode: ExtensionMode = .include)
    case `extension`(caseSensitive: Bool = false)
    case kind
    case size
    case modified
    case accessed
    case created
    case attribute(id: String, label: String, textMode: NameSortMode = .natural)
    case archive(ArchiveColumn)
    case manual
    case random(seed: UInt64)

    var title: String {
        switch self {
        case .name: "名称"
        case .extension: "扩展名"
        case .kind: "类型"
        case .size: "大小"
        case .modified: "修改时间"
        case .accessed: "访问时间"
        case .created: "创建时间"
        case let .attribute(_, label, _): label
        case let .archive(field): field.title
        case .manual: "手动顺序"
        case .random: "随机快照"
        }
    }

    var systemImage: String {
        switch self {
        case .name: "textformat"
        case .extension: "doc.badge.ellipsis"
        case .kind: "square.grid.2x2"
        case .size: "internaldrive"
        case .modified, .accessed: "clock"
        case .created: "calendar"
        case .attribute: "slider.horizontal.3"
        case .archive: "doc.zipper"
        case .manual: "line.3.horizontal"
        case .random: "shuffle"
        }
    }

    var matchesColumnID: String? {
        switch self {
        case .name: "name"
        case .kind, .extension: "kind"
        case .size: "size"
        case .modified: "modified"
        case .accessed: "accessed"
        case let .archive(field): field.columnID
        default: nil
        }
    }
}

struct SortKeySpec: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var key: SortKey
    var direction: SortDirection
    /// Optional per-key override; falls back to `SortSpec.nullPlacement`.
    var nulls: NullPlacement?

    init(id: UUID = UUID(), key: SortKey, direction: SortDirection = .asc, nulls: NullPlacement? = nil) {
        self.id = id
        self.key = key
        self.direction = direction
        self.nulls = nulls
    }

    static func asc(_ key: SortKey) -> SortKeySpec {
        SortKeySpec(key: key, direction: .asc)
    }

    static func desc(_ key: SortKey) -> SortKeySpec {
        SortKeySpec(key: key, direction: .desc)
    }
}

struct SortSpec: Codable, Hashable, Equatable, Sendable {
    static let maxKeys = 16

    var directoryPlacement: DirectoryPlacement
    var nullPlacement: NullPlacement
    var keys: [SortKeySpec]

    init(
        directoryPlacement: DirectoryPlacement = .foldersFirst,
        nullPlacement: NullPlacement = .last,
        keys: [SortKeySpec] = [.asc(.name())]
    ) {
        self.directoryPlacement = directoryPlacement
        self.nullPlacement = nullPlacement
        self.keys = keys
    }

    static let `default` = SortSpec(
        directoryPlacement: .foldersFirst,
        nullPlacement: .last,
        keys: [.desc(.accessed)]
    )

    static let nameAscending = SortSpec()

    /// Older saved directory views can contain the collection-only ordering key.
    var forDirectory: Self {
        guard keys.contains(where: { $0.key == .manual }) else { return self }
        var result = self
        result.keys.removeAll { $0.key == .manual }
        if result.keys.isEmpty { result.keys = Self.default.keys }
        return result
    }

    var randomSeed: UInt64? {
        for entry in keys {
            if case let .random(seed) = entry.key { return seed }
        }
        return nil
    }

    var primaryKey: SortKeySpec? {
        keys.first
    }

    var isDefault: Bool {
        guard directoryPlacement == .foldersFirst,
              nullPlacement == .last,
              keys.count == 1,
              let first = keys.first else { return false }
        return first.key == .accessed
            && first.direction == .desc
            && first.nulls == nil
    }

    /// Returns items sorted deterministically according to the priority chain.
    /// Access-time ties use natural names before the stable item ID.
    func apply(
        to items: [BrowserItem],
        manualOrder: (BrowserItem.ID) -> Int64? = { _ in nil }
    ) -> [BrowserItem] {
        guard items.count > 1 else { return items }
        let prepared = keys.map { spec in
            PreparedSortColumn(
                spec: spec,
                defaultNulls: nullPlacement,
                items: items,
                manualOrder: manualOrder
            )
        }
        let breaksAccessTiesByName = primaryKey?.key == .accessed
        var indices = Array(items.indices)
        indices.sort { li, ri in
            let dirOrder = compareDirectoryPlacement(directoryPlacement, items[li].kind, items[ri].kind)
            if dirOrder != .orderedSame { return dirOrder == .orderedAscending }

            for column in prepared {
                let cmp = column.compare(li, ri, items: items)
                if cmp != .orderedSame { return cmp == .orderedAscending }
            }
            if breaksAccessTiesByName {
                let name = SortCollation.naturalCompare(items[li].name, items[ri].name)
                if name != .orderedSame { return name == .orderedAscending }
            }
            return items[li].id < items[ri].id
        }
        return indices.map { items[$0] }
    }
}

private struct PreparedSortColumn {
    enum Storage {
        case nameDirectNatural
        case nameDirectLex
        case nameSplitNatural(stems: [String], exts: [String?]?)
        case nameSplitLex(stems: [String], exts: [String?]?)
        case namePinyin(folded: [String], stems: [String], exts: [String?]?)
        case fileExtension(exts: [String?], caseSensitive: Bool)
        case kind(exts: [String?])
        case size
        case modified
        case accessed([Int64?])
        case created
        case attribute(values: [SortAttributeValue?], folded: [String?]?, textMode: NameSortMode)
        case archivePacked([UInt64?])
        case archiveRatio([Double?])
        case archiveEncrypted([UInt8?])
        case manual([Int64?])
        case random([UInt64])
    }

    let direction: SortDirection
    let nulls: NullPlacement
    let storage: Storage

    init(
        spec: SortKeySpec,
        defaultNulls: NullPlacement,
        items: [BrowserItem],
        manualOrder: (BrowserItem.ID) -> Int64?
    ) {
        direction = spec.direction
        nulls = spec.nulls ?? defaultNulls
        switch spec.key {
        case let .name(mode, extensionMode):
            switch (mode, extensionMode) {
            case (.natural, .include):
                storage = .nameDirectNatural
            case (.lexicographical, .include):
                storage = .nameDirectLex
            case (.natural, _):
                var stems: [String] = []
                stems.reserveCapacity(items.count)
                var exts: [String?]? = extensionMode == .secondary ? [] : nil
                exts?.reserveCapacity(items.count)
                for item in items {
                    let parts = SortCollation.splitName(for: item, mode: extensionMode)
                    stems.append(parts.stem)
                    exts?.append(parts.ext)
                }
                storage = .nameSplitNatural(stems: stems, exts: exts)
            case (.lexicographical, _):
                var stems: [String] = []
                stems.reserveCapacity(items.count)
                var exts: [String?]? = extensionMode == .secondary ? [] : nil
                exts?.reserveCapacity(items.count)
                for item in items {
                    let parts = SortCollation.splitName(for: item, mode: extensionMode)
                    stems.append(parts.stem)
                    exts?.append(parts.ext)
                }
                storage = .nameSplitLex(stems: stems, exts: exts)
            case (.pinyin, _):
                var folded: [String] = []
                var stems: [String] = []
                folded.reserveCapacity(items.count)
                stems.reserveCapacity(items.count)
                var exts: [String?]? = extensionMode == .secondary ? [] : nil
                exts?.reserveCapacity(items.count)
                for item in items {
                    let parts = SortCollation.splitName(for: item, mode: extensionMode)
                    stems.append(parts.stem)
                    folded.append(SortCollation.pinyinKey(for: parts.stem))
                    exts?.append(parts.ext)
                }
                storage = .namePinyin(folded: folded, stems: stems, exts: exts)
            }
        case let .extension(caseSensitive):
            storage = .fileExtension(exts: items.map(SortCollation.fileExtension), caseSensitive: caseSensitive)
        case .kind:
            storage = .kind(exts: items.map(SortCollation.fileExtension))
        case .size:
            storage = .size
        case .modified:
            storage = .modified
        case .accessed:
            storage = .accessed(items.map { $0.resource?.accessedUnixMillis })
        case .created:
            storage = .created
        case let .attribute(id, _, textMode):
            let values = items.map { $0.attributes[id] }
            let folded: [String?]?
            if textMode == .pinyin {
                folded = values.map { value in
                    switch value {
                    case let .text(s): SortCollation.pinyinKey(for: s)
                    case let .url(u): SortCollation.pinyinKey(for: u)
                    default: nil
                    }
                }
            } else {
                folded = nil
            }
            storage = .attribute(values: values, folded: folded, textMode: textMode)
        case let .archive(field):
            switch field {
            case .packed:
                storage = .archivePacked(items.map { $0.resource?.archivePackedBytes })
            case .ratio:
                storage = .archiveRatio(items.map { $0.resource?.archiveCompressionRatio })
            case .encrypted:
                storage = .archiveEncrypted(items.map { $0.resource?.archiveEncrypted.map { $0 ? 1 : 0 } })
            }
        case .manual:
            storage = .manual(items.map { manualOrder($0.id) })
        case let .random(seed):
            storage = .random(items.map { SortCollation.deterministicRandomRank(seed: seed, stableID: $0.id) })
        }
    }

    func compare(_ li: Int, _ ri: Int, items: [BrowserItem]) -> ComparisonResult {
        switch storage {
        case .nameDirectNatural:
            return direction.apply(SortCollation.naturalCompare(items[li].name, items[ri].name))
        case .nameDirectLex:
            let a = items[li].name
            let b = items[ri].name
            return direction.apply(a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending))
        case let .nameSplitNatural(stems, exts):
            let primary = SortCollation.naturalCompare(stems[li], stems[ri])
            return direction.apply(primary != .orderedSame ? primary : compareOptionalExtension(exts, li, ri))
        case let .nameSplitLex(stems, exts):
            let a = stems[li]
            let b = stems[ri]
            let primary: ComparisonResult = a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
            return direction.apply(primary != .orderedSame ? primary : compareOptionalExtension(exts, li, ri))
        case let .namePinyin(folded, stems, exts):
            let byPinyin = SortCollation.naturalCompare(folded[li], folded[ri])
            let primary = byPinyin != .orderedSame ? byPinyin : SortCollation.naturalCompare(stems[li], stems[ri])
            return direction.apply(primary != .orderedSame ? primary : compareOptionalExtension(exts, li, ri))
        case let .fileExtension(exts, caseSensitive):
            return compareOptional(exts[li], exts[ri], direction: direction, nulls: nulls) {
                SortCollation.naturalCompare($0, $1, caseSensitive: caseSensitive)
            }
        case let .kind(exts):
            let lr = items[li].kind == .directory ? 0 : 1
            let rr = items[ri].kind == .directory ? 0 : 1
            if lr != rr {
                return direction.apply(lr < rr ? .orderedAscending : .orderedDescending)
            }
            return compareOptional(exts[li], exts[ri], direction: direction, nulls: nulls) {
                SortCollation.naturalCompare($0, $1)
            }
        case .size:
            return compareOptional(items[li].byteCount, items[ri].byteCount, direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case .modified:
            return compareOptional(items[li].modifiedAt, items[ri].modifiedAt, direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case let .accessed(values):
            return compareOptional(values[li], values[ri], direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case .created:
            return compareOptional(items[li].createdAt, items[ri].createdAt, direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case let .attribute(values, folded, textMode):
            return compareOptional(values[li], values[ri], direction: direction, nulls: nulls) { a, b in
                compareAttributeValues(
                    a, b,
                    lhsFolded: folded?[li],
                    rhsFolded: folded?[ri],
                    textMode: textMode
                )
            }
        case let .archivePacked(values):
            return compareOptional(values[li], values[ri], direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case let .archiveRatio(values):
            return compareOptional(values[li], values[ri], direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case let .archiveEncrypted(values):
            return compareOptional(values[li], values[ri], direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case let .manual(values):
            return compareOptional(values[li], values[ri], direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        case let .random(ranks):
            let lr = ranks[li]
            let rr = ranks[ri]
            return direction.apply(lr == rr ? .orderedSame : (lr < rr ? .orderedAscending : .orderedDescending))
        }
    }

    private func compareOptionalExtension(_ exts: [String?]?, _ li: Int, _ ri: Int) -> ComparisonResult {
        guard let exts else { return .orderedSame }
        switch (exts[li], exts[ri]) {
        case (nil, nil): return .orderedSame
        case (nil, _?): return .orderedAscending
        case (_?, nil): return .orderedDescending
        case let (a?, b?): return SortCollation.naturalCompare(a, b)
        }
    }
}

enum SortCollation {
    /// A fixed seed keeps the random order stable across refreshes.
    static func deterministicRandomRank(seed: UInt64, stableID: String) -> UInt64 {
        let fnvOffset: UInt64 = 0xcbf2_9ce4_8422_2325
        let fnvPrime: UInt64 = 0x0000_0100_0000_01b3
        var hash = fnvOffset ^ splitmix64(seed)
        for byte in stableID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* fnvPrime
        }
        hash ^= UInt64(stableID.utf8.count)
        return splitmix64(hash)
    }

    private static func splitmix64(_ value: UInt64) -> UInt64 {
        var x = value &+ 0x9e37_79b9_7f4a_7c15
        x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
        x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
        return x ^ (x >> 31)
    }

    static func generateRandomSeed() -> UInt64 {
        UInt64.random(in: 1...UInt64.max)
    }

    /// Splits the final path component matching `NSString.pathExtension` and
    /// `NSString.deletingPathExtension` without bridging to `NSString`.
    private static func splitFileName(_ name: String) -> (stem: String, ext: String)? {
        let utf8 = name.utf8
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x2F { end = prev } else { break }
        }
        var idx = end
        while idx > utf8.startIndex {
            idx = utf8.index(before: idx)
            let byte = utf8[idx]
            if byte == 0x20 || byte == 0x2F { return nil }
            if byte == 0x2E {
                let afterDot = utf8.index(after: idx)
                guard afterDot < end else { return nil }
                // Reject empty prefix, ".", and ".." components.
                if idx == utf8.startIndex { return nil }
                let prev1 = utf8.index(before: idx)
                if utf8[prev1] == 0x2F { return nil }
                if utf8[prev1] == 0x2E {
                    if prev1 == utf8.startIndex { return nil }
                    let prev2 = utf8.index(before: prev1)
                    if utf8[prev2] == 0x2F { return nil }
                    if utf8[prev2] == 0x2E {
                        if prev2 == utf8.startIndex { return nil }
                        let prev3 = utf8.index(before: prev2)
                        if utf8[prev3] == 0x2F { return nil }
                    }
                }
                let stem = String(decoding: utf8[..<idx], as: UTF8.self)
                let ext = String(decoding: utf8[afterDot..<end], as: UTF8.self)
                return (stem, ext)
            }
        }
        return nil
    }

    static func fileExtension(for item: BrowserItem) -> String? {
        guard item.kind != .directory else { return nil }
        return splitFileName(item.name)?.ext
    }

    static func fileStem(for item: BrowserItem) -> String? {
        guard item.kind != .directory, let parts = splitFileName(item.name) else { return nil }
        return parts.stem.isEmpty ? item.name : parts.stem
    }

    static func splitName(for item: BrowserItem, mode: ExtensionMode) -> (stem: String, ext: String?) {
        guard mode != .include, item.kind != .directory, let parts = splitFileName(item.name) else {
            return (item.name, nil)
        }
        switch mode {
        case .include: return (item.name, nil)
        case .exclude: return (parts.stem, nil)
        case .secondary: return (parts.stem, parts.ext)
        }
    }

    static func pinyinKey(for string: String) -> String {
        let mutable = NSMutableString(string: string)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        return (mutable as String)
            .replacingOccurrences(of: "ü", with: "v")
            .replacingOccurrences(of: "Ü", with: "v")
            .lowercased()
    }

    /// Compares decimal runs numerically and optionally folds ASCII case, independent of locale.
    static func naturalCompare(_ lhs: String, _ rhs: String, caseSensitive: Bool = false) -> ComparisonResult {
        if let result = lhs.utf8.withContiguousStorageIfAvailable({ a in
            rhs.utf8.withContiguousStorageIfAvailable { b in
                naturalCompareBytes(a, b, caseSensitive: caseSensitive)
            }
        }), let unwrapped = result {
            return unwrapped
        }
        return naturalCompareUTF8(lhs.utf8, rhs.utf8, caseSensitive: caseSensitive)
    }

    private static func naturalCompareBytes(
        _ a: UnsafeBufferPointer<UInt8>,
        _ b: UnsafeBufferPointer<UInt8>,
        caseSensitive: Bool
    ) -> ComparisonResult {
        let ac = a.count
        let bc = b.count
        var i = 0
        var j = 0
        while i < ac && j < bc {
            let x = a[i]
            let y = b[j]
            if isASCIIDigit(x) && isASCIIDigit(y) {
                let aStart = i
                while i < ac && isASCIIDigit(a[i]) { i += 1 }
                var aTrim = aStart
                while aTrim < i && a[aTrim] == 0x30 { aTrim += 1 }

                let bStart = j
                while j < bc && isASCIIDigit(b[j]) { j += 1 }
                var bTrim = bStart
                while bTrim < j && b[bTrim] == 0x30 { bTrim += 1 }

                let aLen = i - aTrim
                let bLen = j - bTrim
                if aLen != bLen {
                    return aLen < bLen ? .orderedAscending : .orderedDescending
                }
                var k = 0
                while k < aLen {
                    let lx = a[aTrim + k]
                    let rx = b[bTrim + k]
                    if lx != rx {
                        return lx < rx ? .orderedAscending : .orderedDescending
                    }
                    k += 1
                }
            } else {
                let lx = caseSensitive ? x : asciiLower(x)
                let ly = caseSensitive ? y : asciiLower(y)
                if lx != ly {
                    return lx < ly ? .orderedAscending : .orderedDescending
                }
                i += 1
                j += 1
            }
        }
        if ac == bc { return .orderedSame }
        return ac < bc ? .orderedAscending : .orderedDescending
    }

    private static func naturalCompareUTF8(
        _ a: String.UTF8View,
        _ b: String.UTF8View,
        caseSensitive: Bool
    ) -> ComparisonResult {
        var i = a.startIndex
        var j = b.startIndex
        let aEnd = a.endIndex
        let bEnd = b.endIndex
        while i < aEnd && j < bEnd {
            let x = a[i]
            let y = b[j]
            if isASCIIDigit(x) && isASCIIDigit(y) {
                let aStart = i
                while i < aEnd && isASCIIDigit(a[i]) { i = a.index(after: i) }
                var aTrim = aStart
                while aTrim < i && a[aTrim] == 0x30 { aTrim = a.index(after: aTrim) }

                let bStart = j
                while j < bEnd && isASCIIDigit(b[j]) { j = b.index(after: j) }
                var bTrim = bStart
                while bTrim < j && b[bTrim] == 0x30 { bTrim = b.index(after: bTrim) }

                let aLen = a.distance(from: aTrim, to: i)
                let bLen = b.distance(from: bTrim, to: j)
                if aLen != bLen {
                    return aLen < bLen ? .orderedAscending : .orderedDescending
                }
                var li = aTrim
                var ri = bTrim
                while li < i {
                    let lx = a[li]
                    let rx = b[ri]
                    if lx != rx {
                        return lx < rx ? .orderedAscending : .orderedDescending
                    }
                    li = a.index(after: li)
                    ri = b.index(after: ri)
                }
            } else {
                let lx = caseSensitive ? x : asciiLower(x)
                let ly = caseSensitive ? y : asciiLower(y)
                if lx != ly {
                    return lx < ly ? .orderedAscending : .orderedDescending
                }
                i = a.index(after: i)
                j = b.index(after: j)
            }
        }
        let ac = a.count
        let bc = b.count
        if ac == bc { return .orderedSame }
        return ac < bc ? .orderedAscending : .orderedDescending
    }

    static func compareText(_ lhs: String, _ rhs: String, mode: NameSortMode, caseSensitive: Bool = false) -> ComparisonResult {
        switch mode {
        case .natural:
            return naturalCompare(lhs, rhs, caseSensitive: caseSensitive)
        case .lexicographical:
            if lhs == rhs { return .orderedSame }
            return lhs < rhs ? .orderedAscending : .orderedDescending
        case .pinyin:
            let fa = pinyinKey(for: lhs)
            let fb = pinyinKey(for: rhs)
            let primary = naturalCompare(fa, fb)
            if primary != .orderedSame { return primary }
            return naturalCompare(lhs, rhs)
        }
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? byte + 32 : byte
    }
}

private func compareDirectoryPlacement(
    _ placement: DirectoryPlacement,
    _ lhs: BrowserItem.Kind,
    _ rhs: BrowserItem.Kind
) -> ComparisonResult {
    guard placement != .mixed else { return .orderedSame }
    let ld = lhs == .directory
    let rd = rhs == .directory
    if ld == rd { return .orderedSame }
    switch placement {
    case .foldersFirst: return ld ? .orderedAscending : .orderedDescending
    case .foldersLast: return ld ? .orderedDescending : .orderedAscending
    case .mixed: return .orderedSame
    }
}

private func nullOrder(_ placement: NullPlacement, leftIsNull: Bool) -> ComparisonResult {
    switch (placement, leftIsNull) {
    case (.first, true): .orderedAscending
    case (.first, false): .orderedDescending
    case (.last, true): .orderedDescending
    case (.last, false): .orderedAscending
    }
}

private func compareOptional<T>(
    _ lhs: T?,
    _ rhs: T?,
    direction: SortDirection,
    nulls: NullPlacement,
    compare: (T, T) -> ComparisonResult
) -> ComparisonResult {
    switch (lhs, rhs) {
    case (nil, nil): .orderedSame
    case (nil, _?): nullOrder(nulls, leftIsNull: true)
    case (_?, nil): nullOrder(nulls, leftIsNull: false)
    case let (a?, b?): direction.apply(compare(a, b))
    }
}

private func compareAttributeValues(
    _ lhs: SortAttributeValue,
    _ rhs: SortAttributeValue,
    lhsFolded: String?,
    rhsFolded: String?,
    textMode: NameSortMode
) -> ComparisonResult {
    if lhs.typeRank != rhs.typeRank {
        return lhs.typeRank < rhs.typeRank ? .orderedAscending : .orderedDescending
    }
    switch (lhs, rhs) {
    case let (.rating(a), .rating(b)):
        return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case let (.number(a), .number(b)), let (.progress(a), .progress(b)):
        return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case let (.date(a), .date(b)):
        return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case let (.boolean(a), .boolean(b)):
        return a == b ? .orderedSame : (!a && b ? .orderedAscending : .orderedDescending)
    case let (.text(a), .text(b)), let (.url(a), .url(b)):
        if textMode == .pinyin, let fa = lhsFolded, let fb = rhsFolded {
            let folded = SortCollation.naturalCompare(fa, fb)
            if folded != .orderedSame { return folded }
            return SortCollation.naturalCompare(a, b)
        }
        return SortCollation.compareText(a, b, mode: textMode)
    case let (.color(a), .color(b)):
        return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    default:
        return .orderedSame
    }
}

// MARK: - Grouping Specification

enum TimeBucket: String, Codable, Hashable, CaseIterable, Sendable {
    case day
    case month
    case year

    var title: String {
        switch self {
        case .day: "按日"
        case .month: "按月"
        case .year: "按年"
        }
    }
}

enum TagGroupMode: String, Codable, Hashable, CaseIterable, Sendable {
    case first
    case combined

    var title: String {
        switch self {
        case .first: "首个标签"
        case .combined: "组合标签"
        }
    }
}

/// Groups file sizes by binary units.
/// `.zero` (known 0 bytes) is strictly distinct from `.null` (missing/unknown size).
enum SizeBucket: Int, Codable, Hashable, Comparable, CaseIterable, Sendable {
    case zero = 0
    case tiny = 1
    case small = 2
    case medium = 3
    case large = 4
    case huge = 5

    static func from(bytes: Int64) -> SizeBucket {
        let clamped = max(0, bytes)
        let kib: Int64 = 1024
        let mib = 1024 * kib
        let hundredMiB = 100 * mib
        let gib = 1024 * mib
        switch clamped {
        case 0: return .zero
        case 1..<kib: return .tiny
        case kib..<mib: return .small
        case mib..<hundredMiB: return .medium
        case hundredMiB..<gib: return .large
        default: return .huge
        }
    }

    static func < (lhs: SizeBucket, rhs: SizeBucket) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var title: String {
        switch self {
        case .zero: "0 字节"
        case .tiny: "< 1 KB"
        case .small: "1 KB – 1 MB"
        case .medium: "1 MB – 100 MB"
        case .large: "100 MB – 1 GB"
        case .huge: "≥ 1 GB"
        }
    }
}

enum GroupKey: Codable, Hashable, Sendable {
    case kind
    case `extension`(caseSensitive: Bool = false)
    case modified(bucket: TimeBucket = .month)
    case created(bucket: TimeBucket = .month)
    case size
    case attribute(id: String, label: String, textMode: NameSortMode = .natural)
    case tag(mode: TagGroupMode = .first)
    case parent

    var title: String {
        switch self {
        case .kind: "类型"
        case .extension: "扩展名"
        case .modified: "修改时间"
        case .created: "创建时间"
        case .size: "大小区间"
        case let .attribute(_, label, _): label
        case .tag: "标签"
        case .parent: "所在目录"
        }
    }

    var systemImage: String {
        switch self {
        case .kind: "square.grid.2x2"
        case .extension: "doc.badge.ellipsis"
        case .modified: "clock"
        case .created: "calendar"
        case .size: "internaldrive"
        case .attribute: "slider.horizontal.3"
        case .tag: "tag"
        case .parent: "folder"
        }
    }
}

struct GroupKeySpec: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var key: GroupKey
    var direction: SortDirection
    var nulls: NullPlacement?

    init(id: UUID = UUID(), key: GroupKey, direction: SortDirection = .asc, nulls: NullPlacement? = nil) {
        self.id = id
        self.key = key
        self.direction = direction
        self.nulls = nulls
    }

    static func asc(_ key: GroupKey) -> GroupKeySpec {
        GroupKeySpec(key: key, direction: .asc)
    }

    static func desc(_ key: GroupKey) -> GroupKeySpec {
        GroupKeySpec(key: key, direction: .desc)
    }
}

struct GroupSpec: Codable, Hashable, Equatable, Sendable {
    static let maxLevels = 8

    var nullPlacement: NullPlacement
    var levels: [GroupKeySpec]

    init(nullPlacement: NullPlacement = .last, levels: [GroupKeySpec] = []) {
        self.nullPlacement = nullPlacement
        self.levels = levels
    }

    static let none = GroupSpec()

    var isGrouped: Bool {
        !levels.isEmpty
    }

    func hasSameStructure(as other: GroupSpec) -> Bool {
        levels.count == other.levels.count
            && zip(levels, other.levels).allSatisfy { $0.key == $1.key }
    }
}

/// Normalized value uniquely identifying one bucket at a grouping level.
/// `.null` is strictly distinct from `.text("")`, `.number(0)`, `.progress(0)`,
/// `.sizeBucket(.zero)`, and `.boolean(false)`.
enum GroupKeyValue: Codable, Hashable, Sendable {
    case null
    case kind(String)
    case sizeBucket(SizeBucket)
    case year(Int)
    case month(year: Int, month: Int)
    case day(year: Int, month: Int, day: Int)
    case text(String)
    case number(Double)
    case progress(Double)
    case rating(UInt8)
    case boolean(Bool)
    case date(String)
    case url(String)
    case color(String)
    case tag(String)
    case tags([String])

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    fileprivate var typeRank: Int {
        switch self {
        case .null: 0
        case .kind: 1
        case .sizeBucket: 2
        case .year: 3
        case .month: 4
        case .day: 5
        case .rating: 6
        case .number: 7
        case .progress: 8
        case .date: 9
        case .boolean: 10
        case .text: 11
        case .url: 12
        case .color: 13
        case .tag: 14
        case .tags: 15
        }
    }

    var displayTitle: String {
        switch self {
        case .null: "空值 / 未设置"
        case let .kind(k): k
        case let .sizeBucket(bucket): bucket.title
        case let .year(y): String(format: "%04d 年", y)
        case let .month(y, m): String(format: "%04d-%02d", y, m)
        case let .day(y, m, d): String(format: "%04d-%02d-%02d", y, m, d)
        case let .text(s): s.isEmpty ? "空文本" : s
        case let .number(n): n.formatted()
        case let .progress(p): p.formatted(.percent.precision(.fractionLength(0)))
        case let .rating(r): r == 0 ? "0 星" : String(repeating: "★", count: Int(min(r, 5)))
        case let .boolean(b): b ? "是" : "否"
        case let .date(d): d
        case let .url(u): u.isEmpty ? "空链接" : u
        case let .color(c): c
        case let .tag(t): "#\(t)"
        case let .tags(ts): ts.map { "#\($0)" }.joined(separator: " + ")
        }
    }

    /// Stable, readable identifier segment used in `GroupPath.accessibilityKey`.
    var pathToken: String {
        switch self {
        case .null: "null"
        case let .kind(k): "kind:\(k)"
        case let .sizeBucket(b): "size:\(b.rawValue)"
        case let .year(y): String(format: "y:%04d", y)
        case let .month(y, m): String(format: "m:%04d-%02d", y, m)
        case let .day(y, m, d): String(format: "d:%04d-%02d-%02d", y, m, d)
        case let .text(s): "text:\(s)"
        case let .number(n): "num:\(n)"
        case let .progress(p): "prog:\(p)"
        case let .rating(r): "rating:\(r)"
        case let .boolean(b): "bool:\(b)"
        case let .date(d): "date:\(d)"
        case let .url(u): "url:\(u)"
        case let .color(c): "color:\(c)"
        case let .tag(t): "tag:\(t)"
        case let .tags(ts): "tags:\(ts.joined(separator: ","))"
        }
    }
}

struct GroupPath: Codable, Hashable, Sendable {
    var segments: [GroupKeyValue]

    init(segments: [GroupKeyValue] = []) {
        self.segments = segments
    }

    static let root = GroupPath()

    var isRoot: Bool { segments.isEmpty }

    func child(_ segment: GroupKeyValue) -> GroupPath {
        GroupPath(segments: segments + [segment])
    }

    var accessibilityKey: String {
        if segments.isEmpty { return "root" }
        return segments.map(\.pathToken).joined(separator: "/")
    }
}

struct GroupSummary: Equatable, Sendable {
    var itemCount: Int = 0
    var totalSizeBytes: UInt64 = 0
    var sizeKnownCount: Int = 0
    var sizeUnknownCount: Int = 0
    var totalDurationMS: UInt64 = 0
    var durationKnownCount: Int = 0
    var durationUnknownCount: Int = 0

    static func from(item: BrowserItem) -> GroupSummary {
        let size: (UInt64, Int, Int)
        if let bytes = item.byteCount, bytes >= 0 {
            size = (UInt64(bytes), 1, 0)
        } else {
            size = (0, 0, 1)
        }
        let duration: (UInt64, Int, Int)
        if let ms = item.durationMS {
            duration = (ms, 1, 0)
        } else {
            duration = (0, 0, 1)
        }
        return GroupSummary(
            itemCount: 1,
            totalSizeBytes: size.0,
            sizeKnownCount: size.1,
            sizeUnknownCount: size.2,
            totalDurationMS: duration.0,
            durationKnownCount: duration.1,
            durationUnknownCount: duration.2
        )
    }

    mutating func merge(_ other: GroupSummary) {
        itemCount += other.itemCount
        totalSizeBytes = totalSizeBytes.addingReportingOverflow(other.totalSizeBytes).partialValue
        sizeKnownCount += other.sizeKnownCount
        sizeUnknownCount += other.sizeUnknownCount
        totalDurationMS = totalDurationMS.addingReportingOverflow(other.totalDurationMS).partialValue
        durationKnownCount += other.durationKnownCount
        durationUnknownCount += other.durationUnknownCount
    }

    var hasAvailableSize: Bool { sizeKnownCount > 0 }
    var hasAvailableDuration: Bool { durationKnownCount > 0 }

    var sizeLabel: String {
        guard hasAvailableSize else { return "—" }
        let value = Int64(clamping: totalSizeBytes)
        return value == 0 ? "0 字节" : value.formatted(.byteCount(style: .file))
    }

    var durationLabel: String {
        guard hasAvailableDuration else { return "—" }
        return SortGroupFormatting.formatDuration(ms: totalDurationMS)
    }

    var compactSummaryText: String {
        var parts = ["\(itemCount) 项"]
        if hasAvailableSize {
            parts.append(sizeLabel)
        }
        if hasAvailableDuration {
            parts.append(durationLabel)
        }
        return parts.joined(separator: " · ")
    }
}

struct GroupNode: Identifiable, Sendable {
    var id: GroupPath { path }
    let path: GroupPath
    let depth: Int
    let key: GroupKey
    let value: GroupKeyValue
    let summary: GroupSummary
    let children: [GroupNode]
    let items: [BrowserItem]

    func collectMemberIDs(into out: inout [BrowserItem.ID]) {
        if children.isEmpty {
            out.append(contentsOf: items.map(\.id))
        } else {
            for child in children {
                child.collectMemberIDs(into: &out)
            }
        }
    }

    var memberIDs: [BrowserItem.ID] {
        var out: [BrowserItem.ID] = []
        out.reserveCapacity(summary.itemCount)
        collectMemberIDs(into: &out)
        return out
    }

    func collectPaths(into out: inout [GroupPath]) {
        out.append(path)
        for child in children {
            child.collectPaths(into: &out)
        }
    }
}

enum GroupedBrowserRow: Identifiable, Sendable {
    case header(GroupNode, isCollapsed: Bool, depth: Int)
    case item(BrowserItem, groupPath: GroupPath, depth: Int)

    enum RowID: Hashable, Sendable {
        case header(GroupPath)
        case item(BrowserItem.ID)
    }

    var id: RowID {
        switch self {
        case let .header(node, _, _): .header(node.path)
        case let .item(item, _, _): .item(item.id)
        }
    }
}

enum GroupSelectionState: String, Equatable, Sendable {
    case none
    case partial
    case all

    var systemImage: String {
        switch self {
        case .none: "circle"
        case .partial: "minus.circle.fill"
        case .all: "checkmark.circle.fill"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .none: "未选中此分组"
        case .partial: "部分选中此分组"
        case .all: "已全选此分组"
        }
    }
}

struct GroupedSnapshot: Sendable {
    let groupSpec: GroupSpec
    let sortSpec: SortSpec
    let summary: GroupSummary
    let groups: [GroupNode]
    let orderedItems: [BrowserItem]

    static func build(
        orderedItems sorted: [BrowserItem],
        groupSpec: GroupSpec,
        sortSpec: SortSpec
    ) -> GroupedSnapshot {
        guard groupSpec.isGrouped else {
            var total = GroupSummary()
            for item in sorted { total.merge(.from(item: item)) }
            return GroupedSnapshot(
                groupSpec: groupSpec,
                sortSpec: sortSpec,
                summary: total,
                groups: [],
                orderedItems: sorted
            )
        }
        let groups = buildLevel(
            items: sorted,
            levels: groupSpec.levels,
            defaultNulls: groupSpec.nullPlacement,
            levelIndex: 0,
            parentPath: .root
        )
        var total = GroupSummary()
        for group in groups { total.merge(group.summary) }
        return GroupedSnapshot(
            groupSpec: groupSpec,
            sortSpec: sortSpec,
            summary: total,
            groups: groups,
            orderedItems: sorted
        )
    }

    var allGroupPaths: [GroupPath] {
        var out: [GroupPath] = []
        for group in groups {
            group.collectPaths(into: &out)
        }
        return out
    }

    func findGroup(_ path: GroupPath) -> GroupNode? {
        guard !path.isRoot else { return nil }
        var nodes = groups
        var current: GroupNode?
        for segment in path.segments {
            guard let found = nodes.first(where: { $0.value == segment }) else { return nil }
            current = found
            nodes = found.children
        }
        return current
    }

    func memberIDs(for path: GroupPath) -> [BrowserItem.ID] {
        if path.isRoot {
            return orderedItems.map(\.id)
        }
        return findGroup(path)?.memberIDs ?? []
    }

    func selectionState(for path: GroupPath, selectedIDs: Set<BrowserItem.ID>) -> GroupSelectionState {
        let members = memberIDs(for: path)
        guard !members.isEmpty else { return .none }
        let selectedCount = members.reduce(0) { $0 + (selectedIDs.contains($1) ? 1 : 0) }
        if selectedCount == 0 { return .none }
        if selectedCount == members.count { return .all }
        return .partial
    }

    func visibleRows(collapsedPaths: Set<GroupPath>) -> [GroupedBrowserRow] {
        guard !groups.isEmpty else {
            return orderedItems.map { .item($0, groupPath: .root, depth: 0) }
        }
        var out: [GroupedBrowserRow] = []
        for group in groups {
            Self.emitVisibleRows(group, collapsedPaths: collapsedPaths, into: &out)
        }
        return out
    }

    private static func emitVisibleRows(
        _ node: GroupNode,
        collapsedPaths: Set<GroupPath>,
        into out: inout [GroupedBrowserRow]
    ) {
        let collapsed = collapsedPaths.contains(node.path)
        out.append(.header(node, isCollapsed: collapsed, depth: node.depth))
        guard !collapsed else { return }
        if node.children.isEmpty {
            for item in node.items {
                out.append(.item(item, groupPath: node.path, depth: node.depth))
            }
        } else {
            for child in node.children {
                Self.emitVisibleRows(child, collapsedPaths: collapsedPaths, into: &out)
            }
        }
    }

    private static func buildLevel(
        items: [BrowserItem],
        levels: [GroupKeySpec],
        defaultNulls: NullPlacement,
        levelIndex: Int,
        parentPath: GroupPath
    ) -> [GroupNode] {
        let spec = levels[levelIndex]
        let nulls = spec.nulls ?? defaultNulls
        var buckets: [GroupKeyValue: [BrowserItem]] = [:]
        for item in items {
            let value = extractGroupValue(for: spec.key, from: item)
            buckets[value, default: []].append(item)
        }
        var pinyinByKey: [GroupKeyValue: String] = [:]
        if case let .attribute(_, _, textMode) = spec.key, textMode == .pinyin {
            pinyinByKey.reserveCapacity(buckets.count)
            for key in buckets.keys {
                switch key {
                case let .text(s): pinyinByKey[key] = SortCollation.pinyinKey(for: s)
                case let .url(u): pinyinByKey[key] = SortCollation.pinyinKey(for: u)
                default: break
                }
            }
        }
        let sortedKeys = buckets.keys.sorted { lhs, rhs in
            compareGroupKeyValue(
                lhs, rhs,
                key: spec.key,
                direction: spec.direction,
                nulls: nulls,
                lhsFolded: pinyinByKey[lhs],
                rhsFolded: pinyinByKey[rhs]
            ) == .orderedAscending
        }
        let isLeaf = levelIndex + 1 == levels.count
        var nodes: [GroupNode] = []
        nodes.reserveCapacity(sortedKeys.count)
        for value in sortedKeys {
            let bucketItems = buckets[value] ?? []
            let path = parentPath.child(value)
            if isLeaf {
                var sum = GroupSummary()
                for item in bucketItems { sum.merge(.from(item: item)) }
                nodes.append(GroupNode(
                    path: path,
                    depth: levelIndex + 1,
                    key: spec.key,
                    value: value,
                    summary: sum,
                    children: [],
                    items: bucketItems
                ))
            } else {
                let children = buildLevel(
                    items: bucketItems,
                    levels: levels,
                    defaultNulls: defaultNulls,
                    levelIndex: levelIndex + 1,
                    parentPath: path
                )
                var sum = GroupSummary()
                for child in children { sum.merge(child.summary) }
                nodes.append(GroupNode(
                    path: path,
                    depth: levelIndex + 1,
                    key: spec.key,
                    value: value,
                    summary: sum,
                    children: children,
                    items: []
                ))
            }
        }
        return nodes
    }
}

private func extractGroupValue(for key: GroupKey, from item: BrowserItem) -> GroupKeyValue {
    switch key {
    case .kind:
        if item.kind == .application { return .kind(item.typeLabel) }
        return .kind(item.kind == .directory ? "文件夹" : "文件")
    case let .extension(caseSensitive):
        guard let raw = SortCollation.fileExtension(for: item) else { return .null }
        return .text(caseSensitive ? raw : raw.lowercased())
    case let .modified(bucket):
        guard let date = item.modifiedAt else { return .null }
        return timeBucketValue(for: date, bucket: bucket)
    case let .created(bucket):
        guard let date = item.createdAt else { return .null }
        return timeBucketValue(for: date, bucket: bucket)
    case .size:
        guard let bytes = item.byteCount, bytes >= 0 else { return .null }
        return .sizeBucket(SizeBucket.from(bytes: bytes))
    case let .attribute(id, _, _):
        guard let value = item.attributes[id] else { return .null }
        return value.toGroupKeyValue()
    case let .tag(mode):
        guard let tags = item.tagIDs else { return .null }
        let normalized = Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        guard !normalized.isEmpty else { return .null }
        switch mode {
        case .first: return .tag(normalized[0])
        case .combined: return .tags(normalized)
        }
    case .parent:
        if let origin = item.flatOrigin?.label, !origin.isEmpty {
            return .text(origin)
        }
        if let bytes = item.resource?.address.local.path, !bytes.isEmpty {
            let full = String(decoding: bytes, as: UTF8.self)
            let parent = (full as NSString).deletingLastPathComponent
            return parent.isEmpty ? .null : .text(parent)
        }
        return .null
    }
}

private func timeBucketValue(for date: Date, bucket: TimeBucket) -> GroupKeyValue {
    let parts = SortGroupFormatting.utcGregorian.dateComponents([.year, .month, .day], from: date)
    guard let year = parts.year else { return .null }
    switch bucket {
    case .year:
        return .year(year)
    case .month:
        guard let month = parts.month else { return .null }
        return .month(year: year, month: month)
    case .day:
        guard let month = parts.month, let day = parts.day else { return .null }
        return .day(year: year, month: month, day: day)
    }
}

private func compareGroupKeyValue(
    _ lhs: GroupKeyValue,
    _ rhs: GroupKeyValue,
    key: GroupKey,
    direction: SortDirection,
    nulls: NullPlacement,
    lhsFolded: String? = nil,
    rhsFolded: String? = nil
) -> ComparisonResult {
    switch (lhs, rhs) {
    case (.null, .null): return .orderedSame
    case (.null, _): return nullOrder(nulls, leftIsNull: true)
    case (_, .null): return nullOrder(nulls, leftIsNull: false)
    default: break
    }
    if lhs.typeRank != rhs.typeRank {
        return direction.apply(lhs.typeRank < rhs.typeRank ? .orderedAscending : .orderedDescending)
    }
    let textMode: NameSortMode
    let caseSensitive: Bool
    switch key {
    case let .attribute(_, _, mode):
        textMode = mode
        caseSensitive = false
    case let .extension(sensitive):
        textMode = .natural
        caseSensitive = sensitive
    default:
        textMode = .natural
        caseSensitive = false
    }
    let raw: ComparisonResult
    switch (lhs, rhs) {
    case let (.kind(a), .kind(b)):
        if a == b { raw = .orderedSame }
        else if a == "文件夹" { raw = .orderedAscending }
        else if b == "文件夹" { raw = .orderedDescending }
        else { raw = SortCollation.naturalCompare(a, b) }
    case let (.sizeBucket(a), .sizeBucket(b)):
        raw = a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case let (.year(a), .year(b)):
        raw = a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case let (.month(ay, am), .month(by, bm)):
        raw = (ay, am) == (by, bm) ? .orderedSame : ((ay, am) < (by, bm) ? .orderedAscending : .orderedDescending)
    case let (.day(ay, am, ad), .day(by, bm, bd)):
        raw = (ay, am, ad) == (by, bm, bd) ? .orderedSame : ((ay, am, ad) < (by, bm, bd) ? .orderedAscending : .orderedDescending)
    case let (.text(a), .text(b)), let (.url(a), .url(b)):
        let c: ComparisonResult
        if textMode == .pinyin {
            let fa = lhsFolded ?? SortCollation.pinyinKey(for: a)
            let fb = rhsFolded ?? SortCollation.pinyinKey(for: b)
            let folded = SortCollation.naturalCompare(fa, fb)
            c = folded != .orderedSame ? folded : SortCollation.naturalCompare(a, b)
        } else {
            c = SortCollation.compareText(a, b, mode: textMode, caseSensitive: caseSensitive)
        }
        raw = c != .orderedSame ? c : (a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending))
    case let (.tag(a), .tag(b)):
        let c = SortCollation.naturalCompare(a, b)
        raw = c != .orderedSame ? c : (a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending))
    case let (.tags(a), .tags(b)):
        let ja = a.joined(separator: "\0")
        let jb = b.joined(separator: "\0")
        raw = ja == jb ? .orderedSame : (ja < jb ? .orderedAscending : .orderedDescending)
    case let (.number(a), .number(b)), let (.progress(a), .progress(b)):
        raw = a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case let (.rating(a), .rating(b)):
        raw = a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    case let (.boolean(a), .boolean(b)):
        raw = a == b ? .orderedSame : (!a && b ? .orderedAscending : .orderedDescending)
    case let (.date(a), .date(b)), let (.color(a), .color(b)):
        raw = a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    default:
        raw = lhs.pathToken == rhs.pathToken ? .orderedSame : (lhs.pathToken < rhs.pathToken ? .orderedAscending : .orderedDescending)
    }
    return direction.apply(raw)
}

enum SortGroupFormatting {
    static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func utcDateString(for date: Date) -> String {
        let parts = utcGregorian.dateComponents([.year, .month, .day], from: date)
        guard let y = parts.year, let m = parts.month, let d = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func formatDuration(ms: UInt64) -> String {
        let totalSeconds = ms / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
