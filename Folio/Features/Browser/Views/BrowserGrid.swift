import SwiftUI

enum GridIconSize: Int, CaseIterable, Codable {
    case small = 48, medium = 80, large = 128

    var title: String {
        switch self {
        case .small: "小图标"
        case .medium: "中图标"
        case .large: "大图标"
        }
    }
}

extension FileViewKind {
    var supportsArchive: Bool {
        switch self {
        case .list, .grid, .compact, .gallery, .masonry: true
        default: false
        }
    }
}

struct BrowserArrangementMenu: View {
    let target: any FileViewTarget

    var body: some View {
        choice(.list, "列表", "list.bullet")
        choice(.grid, "图标网格", "square.grid.2x2")
        choice(.compact, "紧凑排列", "square.grid.3x2")
        if let browser = target as? BrowserState {
            choice(.columns, "分栏浏览", "rectangle.split.3x1")
            choice(.calendar, "日历", "calendar")
            if browser.collectionID != nil {
                choice(.board, "看板", "rectangle.split.3x1.fill")
            }
        }
        choice(.treemap, "空间占用树状图", "rectangle.split.2x2")
        choice(.map, "地图", "map")
        choice(.graph, "关系图", "point.3.connected.trianglepath.dotted")
        choice(.canvas, "画布", "rectangle.on.rectangle.angled")
        choice(.timeline, "时间线", "chart.bar.xaxis")
        choice(.gallery, "画廊", "rectangle.bottomthird.inset.filled")
        choice(.masonry, "瀑布流", "rectangle.grid.2x2")
        if target.viewKind == .grid || target.viewKind == .masonry {
            Menu("图标大小") {
                ForEach(GridIconSize.allCases, id: \.self) { size in
                    Button { target.iconSize = size } label: {
                        Label(size.title, systemImage: size == (target.iconSize ?? .medium) ? "checkmark" : "square")
                    }
                }
            }
        }
    }

    @ViewBuilder private func choice(_ kind: FileViewKind, _ title: String, _ image: String) -> some View {
        if (target as? BrowserState)?.isArchiveListing != true || kind.supportsArchive {
            Button {
                target.viewKind = kind
            } label: {
                Label(title, systemImage: target.viewKind == kind ? "checkmark" : image)
            }
            .accessibilityIdentifier("arrangement." + kind.rawValue)
        }
    }
}

/// Use the pane width, not the window width. Keep a stable height for
/// placeholders so paging never changes the position of another resource.
struct BrowserGridLayout: Equatable {
    static let inset: CGFloat = 8
    static let gap: CGFloat = 4
    let compact: Bool
    let gallery: Bool
    let masonry: Bool
    static let stripWidth: CGFloat = 90
    static let stripHeight: CGFloat = 80
    var cellWidth: CGFloat? { gallery ? Self.stripWidth : nil }
    var title: String { masonry ? "瀑布流" : gallery ? "画廊" : compact ? "紧凑排列" : "图标网格" }
    let count: Int
    let edge: CGFloat
    var height: CGFloat { gallery ? Self.stripHeight : compact ? 28 : edge + 48 }
    var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: Self.gap), count: count)
    }

    init?(kind: FileViewKind, size: GridIconSize?, width: CGFloat) {
        guard kind == .compact || kind == .grid || kind == .gallery || kind == .masonry else { return nil }
        compact = kind == .compact
        gallery = kind == .gallery
        masonry = kind == .masonry
        if gallery {
            edge = 52
            count = 1
            return
        }
        let available = max(0, width - 2 * Self.inset)
        let requested = CGFloat((size ?? .medium).rawValue)
        if masonry {
            count = max(1, Int((available + Self.gap) / (requested + 40 + Self.gap)))
            edge = max(1, (available + Self.gap) / CGFloat(count) - Self.gap - 12)
            return
        }
        let minimum = compact ? 172 : max(108, requested + 20)
        count = max(1, Int((available + Self.gap) / (minimum + Self.gap)))
        edge = compact ? 16 : max(1, min(requested, available - 12))
    }

    func visibleRows(offset: CGFloat, viewport: CGFloat, total: Int) -> Range<Int> {
        let pitch = (cellWidth ?? height) + Self.gap
        let first = Int(floor(max(0, offset) / pitch)) * count
        let end = Int(ceil(max(0, offset + viewport) / pitch)) * count
        return min(first, total)..<min(end, total)
    }
}

struct BrowserGridLabel: View {
    let item: BrowserItem
    let title: Text
    let grid: BrowserGridLayout
    let browser: BrowserState
    var tile: MasonryTile?

    var body: some View {
        if let tile {
            VStack(spacing: 3) {
                Group {
                    #if os(macOS)
                    if let archive = browser.archiveOwner?.archive, archive.list === browser {
                        ArchiveMemberPreview(item: item, session: archive, tile: tile)
                    } else {
                        MasonryThumbnail(item: item, browser: browser, tile: tile)
                    }
                    #else
                    MasonryThumbnail(item: item, browser: browser, tile: tile)
                    #endif
                }
                    .frame(width: grid.edge, height: tile.imageHeight)
                title.renamable(item, in: browser).font(.callout).truncationMode(.middle)
                if let origin = item.flatOrigin {
                    Text(verbatim: origin.label)
                        .font(.caption.weight(origin.beginsGroup ? .semibold : .regular))
                        .foregroundStyle(.secondary)
                        .truncationMode(.head)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
        } else if grid.compact {
            HStack(spacing: 6) {
                Image(item: item).fileIconSize(grid.edge).foregroundStyle(.secondary)
                title.renamable(item, in: browser).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 4) {
                #if os(macOS)
                if let archive = browser.archiveOwner?.archive, archive.list === browser {
                    ArchiveMemberPreview(item: item, session: archive)
                        .frame(width: grid.edge, height: grid.edge)
                } else {
                    LocalThumbnailView(item: item, context: browser.localFiles?.context, points: grid.edge)
                }
                #else
                Image(item: item).fileIconSize(grid.edge)
                #endif
                title.renamable(item, in: browser).font(.callout)
                    .lineLimit(grid.gallery ? 1 : 2, reservesSpace: true)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

extension BrowserState {
    /// A checkbox/professional focus may point to an unselected item. Prefer a
    /// selected resource when changing layouts, even after its page was evicted.
    var arrangementAnchor: BrowserItem.ID? {
        if let focusedID, isSelected(focusedID) { return focusedID }
        return selectedItems.first?.id ?? focusedID ?? visibleScrollAnchor
    }

    func selectGridItem(_ item: BrowserItem, in ordered: [BrowserItem], toggle: Bool, anchor: BrowserItem.ID?) {
        guard requestID == nil else { return }
        guard selectionMode == .standard else { return focusRow(item.id) }
        if let anchor {
            let range: [BrowserItem]
            if let window = directory?.window {
                guard let first = window.index(of: anchor), let last = window.index(of: item.id) else { return }
                let rows = min(first, last)...max(first, last)
                guard rows.count <= DirectoryWindow.selectionLimit else { return }
                range = rows.compactMap { window[$0] }
                guard range.count == rows.count else { return }
            } else {
                guard let first = ordered.firstIndex(where: { $0.id == anchor }),
                      let last = ordered.firstIndex(where: { $0.id == item.id }) else { return }
                range = Array(ordered[min(first, last)...max(first, last)])
            }
            select(Set(range.map(\.id)), focus: item.id)
        } else if toggle {
            if resultSelection != nil, let index = directory?.window?.index(of: item.id) {
                updateResult([index], selected: !isSelected(item.id), focus: item.id)
            } else {
                select(selectedIDs.symmetricDifference([item.id]), focus: item.id)
            }
        } else {
            focusRow(item.id)
        }
    }
}
