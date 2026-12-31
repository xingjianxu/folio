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
        case .modified: "clock"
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

struct SortSpec: Codable, Equatable, Sendable {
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
        keys: [.asc(.name(mode: .natural, extensionMode: .include))]
    )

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
        return first.key == .name(mode: .natural, extensionMode: .include)
            && first.direction == .asc
            && first.nulls == nil
    }

    /// Compares semantics ignoring row UUID identities.
    func isSemanticallyEqual(to other: SortSpec) -> Bool {
        directoryPlacement == other.directoryPlacement
            && nullPlacement == other.nullPlacement
            && keys.count == other.keys.count
            && zip(keys, other.keys).allSatisfy {
                $0.key == $1.key && $0.direction == $1.direction && $0.nulls == $1.nulls
            }
    }

    /// Returns items sorted deterministically according to the priority chain.
    /// Ties are always broken by ascending `item.id`.
    func apply(
        to items: [BrowserItem],
        manualOrder: (BrowserItem.ID) -> Int64? = { _ in nil }
    ) -> [BrowserItem] {
        guard items.count > 1 else { return items }
        // Pre-compute pinyin folded keys once per item for O(N) collation work.
        let pinyinCache = buildPinyinCache(for: items)
        return items.sorted { lhs, rhs in
            let dirOrder = compareDirectoryPlacement(directoryPlacement, lhs.kind, rhs.kind)
            if dirOrder != .orderedSame { return dirOrder == .orderedAscending }

            for spec in keys {
                let nulls = spec.nulls ?? nullPlacement
                let cmp = compareKey(
                    spec.key,
                    direction: spec.direction,
                    nulls: nulls,
                    lhs: lhs,
                    rhs: rhs,
                    manualOrder: manualOrder,
                    pinyinCache: pinyinCache
                )
                if cmp != .orderedSame { return cmp == .orderedAscending }
            }
            return lhs.id < rhs.id
        }
    }

    private func buildPinyinCache(for items: [BrowserItem]) -> [BrowserItem.ID: [String: String]] {
        let needsNamePinyin = keys.contains {
            if case .name(mode: .pinyin, _) = $0.key { return true }
            return false
        }
        let pinyinAttrs = keys.compactMap { entry -> String? in
            if case let .attribute(id, _, textMode) = entry.key, textMode == .pinyin { return id }
            return nil
        }
        guard needsNamePinyin || !pinyinAttrs.isEmpty else { return [:] }
        var cache: [BrowserItem.ID: [String: String]] = [:]
        for item in items {
            var entry: [String: String] = [:]
            if needsNamePinyin {
                entry["__name__"] = SortCollation.pinyinKey(for: item.name)
                if let stem = SortCollation.fileStem(for: item) {
                    entry["__stem__"] = SortCollation.pinyinKey(for: stem)
                }
            }
            for attrID in pinyinAttrs {
                if case let .text(s)? = item.attributes[attrID] {
                    entry[attrID] = SortCollation.pinyinKey(for: s)
                } else if case let .url(u)? = item.attributes[attrID] {
                    entry[attrID] = SortCollation.pinyinKey(for: u)
                }
            }
            cache[item.id] = entry
        }
        return cache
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

    static func fileExtension(for item: BrowserItem) -> String? {
        guard item.kind != .directory else { return nil }
        let raw = (item.name as NSString).pathExtension
        return raw.isEmpty ? nil : raw
    }

    static func fileStem(for item: BrowserItem) -> String? {
        guard item.kind != .directory else { return nil }
        let ext = (item.name as NSString).pathExtension
        guard !ext.isEmpty else { return nil }
        let stemLen = item.name.count - ext.count - 1
        guard stemLen > 0 else { return item.name }
        return String(item.name.prefix(stemLen))
    }

    static func splitName(for item: BrowserItem, mode: ExtensionMode) -> (stem: String, ext: String?) {
        guard mode != .include, let ext = fileExtension(for: item) else {
            return (item.name, nil)
        }
        let stem = (item.name as NSString).deletingPathExtension
        switch mode {
        case .include: return (item.name, nil)
        case .exclude: return (stem, nil)
        case .secondary: return (stem, ext)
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
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var i = 0
        var j = 0
        while i < a.count && j < b.count {
            let x = a[i]
            let y = b[j]
            if isASCIIDigit(x) && isASCIIDigit(y) {
                let left = takeDigits(from: a, index: &i)
                let right = takeDigits(from: b, index: &j)
                if left.count != right.count {
                    return left.count < right.count ? .orderedAscending : .orderedDescending
                }
                for (lx, rx) in zip(left, right) where lx != rx {
                    return lx < rx ? .orderedAscending : .orderedDescending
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
        if a.count == b.count { return .orderedSame }
        return a.count < b.count ? .orderedAscending : .orderedDescending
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

    private static func takeDigits(from bytes: [UInt8], index: inout Int) -> ArraySlice<UInt8> {
        let start = index
        while index < bytes.count && isASCIIDigit(bytes[index]) {
            index += 1
        }
        var trimmed = start
        while trimmed < index && bytes[trimmed] == 0x30 {
            trimmed += 1
        }
        return bytes[trimmed..<index]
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

private func compareKey(
    _ key: SortKey,
    direction: SortDirection,
    nulls: NullPlacement,
    lhs: BrowserItem,
    rhs: BrowserItem,
    manualOrder: (BrowserItem.ID) -> Int64?,
    pinyinCache: [BrowserItem.ID: [String: String]]
) -> ComparisonResult {
    switch key {
    case let .name(mode, extensionMode):
        let (lStem, lExt) = SortCollation.splitName(for: lhs, mode: extensionMode)
        let (rStem, rExt) = SortCollation.splitName(for: rhs, mode: extensionMode)
        let primary: ComparisonResult
        switch mode {
        case .natural:
            primary = SortCollation.naturalCompare(lStem, rStem)
        case .lexicographical:
            primary = lStem == rStem ? .orderedSame : (lStem < rStem ? .orderedAscending : .orderedDescending)
        case .pinyin:
            let lk = extensionMode == .include ? "__name__" : "__stem__"
            let fa = pinyinCache[lhs.id]?[lk] ?? SortCollation.pinyinKey(for: lStem)
            let fb = pinyinCache[rhs.id]?[lk] ?? SortCollation.pinyinKey(for: rStem)
            let folded = SortCollation.naturalCompare(fa, fb)
            primary = folded != .orderedSame ? folded : SortCollation.naturalCompare(lStem, rStem)
        }
        let combined: ComparisonResult
        if primary != .orderedSame {
            combined = primary
        } else {
            switch (lExt, rExt) {
            case (nil, nil): combined = .orderedSame
            case (nil, _?): combined = .orderedAscending
            case (_?, nil): combined = .orderedDescending
            case let (a?, b?): combined = SortCollation.naturalCompare(a, b)
            }
        }
        return direction.apply(combined)

    case let .extension(caseSensitive):
        return compareOptional(
            SortCollation.fileExtension(for: lhs),
            SortCollation.fileExtension(for: rhs),
            direction: direction,
            nulls: nulls
        ) { SortCollation.naturalCompare($0, $1, caseSensitive: caseSensitive) }

    case .kind:
        let lr = lhs.kind == .directory ? 0 : 1
        let rr = rhs.kind == .directory ? 0 : 1
        if lr != rr {
            return direction.apply(lr < rr ? .orderedAscending : .orderedDescending)
        }
        return compareOptional(
            SortCollation.fileExtension(for: lhs),
            SortCollation.fileExtension(for: rhs),
            direction: direction,
            nulls: nulls
        ) { SortCollation.naturalCompare($0, $1) }

    case .size:
        return compareOptional(lhs.byteCount, rhs.byteCount, direction: direction, nulls: nulls) {
            $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
        }

    case .modified:
        return compareOptional(lhs.modifiedAt, rhs.modifiedAt, direction: direction, nulls: nulls) {
            $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
        }

    case .created:
        return compareOptional(lhs.createdAt, rhs.createdAt, direction: direction, nulls: nulls) {
            $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
        }

    case let .attribute(id, _, textMode):
        return compareOptional(
            lhs.attributes[id],
            rhs.attributes[id],
            direction: direction,
            nulls: nulls
        ) { a, b in
            compareAttributeValues(
                a, b,
                lhsFolded: pinyinCache[lhs.id]?[id],
                rhsFolded: pinyinCache[rhs.id]?[id],
                textMode: textMode
            )
        }

    case let .archive(field):
        func order<T: Comparable>(_ lhs: T?, _ rhs: T?) -> ComparisonResult {
            compareOptional(lhs, rhs, direction: direction, nulls: nulls) {
                $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
            }
        }
        switch field {
        case .packed: return order(lhs.resource?.archivePackedBytes, rhs.resource?.archivePackedBytes)
        case .ratio: return order(lhs.resource?.archiveCompressionRatio, rhs.resource?.archiveCompressionRatio)
        case .encrypted:
            return order(lhs.resource?.archiveEncrypted.map { $0 ? 1 : 0 }, rhs.resource?.archiveEncrypted.map { $0 ? 1 : 0 })
        }

    case .manual:
        return compareOptional(manualOrder(lhs.id), manualOrder(rhs.id), direction: direction, nulls: nulls) {
            $0 == $1 ? .orderedSame : ($0 < $1 ? .orderedAscending : .orderedDescending)
        }

    case let .random(seed):
        let lr = SortCollation.deterministicRandomRank(seed: seed, stableID: lhs.id)
        let rr = SortCollation.deterministicRandomRank(seed: seed, stableID: rhs.id)
        return direction.apply(lr == rr ? .orderedSame : (lr < rr ? .orderedAscending : .orderedDescending))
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

struct GroupSpec: Codable, Equatable, Sendable {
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
    var depth: Int { segments.count }
    var last: GroupKeyValue? { segments.last }

    func child(_ segment: GroupKeyValue) -> GroupPath {
        GroupPath(segments: segments + [segment])
    }

    func parent() -> GroupPath? {
        guard !segments.isEmpty else { return nil }
        return GroupPath(segments: Array(segments.dropLast()))
    }

    func starts(with prefix: GroupPath) -> Bool {
        segments.count >= prefix.segments.count
            && Array(segments.prefix(prefix.segments.count)) == prefix.segments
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
        items: [BrowserItem],
        groupSpec: GroupSpec,
        sortSpec: SortSpec,
        manualOrder: (BrowserItem.ID) -> Int64? = { _ in nil }
    ) -> GroupedSnapshot {
        let sorted = sortSpec.apply(to: items, manualOrder: manualOrder)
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
        let sortedKeys = buckets.keys.sorted { lhs, rhs in
            compareGroupKeyValue(
                lhs, rhs,
                key: spec.key,
                direction: spec.direction,
                nulls: nulls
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
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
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
    nulls: NullPlacement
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
        let c = SortCollation.compareText(a, b, mode: textMode, caseSensitive: caseSensitive)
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
    static func utcDateString(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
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
