import SwiftUI

extension BrowserState {
    /// The strip can evict the current page without changing the lead item.
    /// Local filters and collapsed groups, however, exclude rows from the result.
    func galleryItem(in ordered: [BrowserItem]) -> BrowserItem? {
        guard let focusedID, requestID == nil, failedLocation == nil else { return nil }
        if directory?.window != nil { return focusedItem }
        return ordered.first { $0.id == focusedID }
    }
}

struct BrowserGallery<Strip: View>: View {
    let item: BrowserItem?
    let browser: BrowserState
    var locate: (() -> Void)?
    @ViewBuilder let strip: () -> Strip

    var body: some View {
        VStack(spacing: 0) {
            if let item {
                Group {
                    #if os(macOS)
                    if let archive = browser.archiveOwner?.archive, archive.list === browser {
                        ArchiveMemberPreview(item: item, session: archive, gallery: true)
                    } else {
                        FilePreviewContent(item: item, localFiles: browser.localFiles)
                    }
                    #else
                    FilePreviewContent(item: item, localFiles: browser.localFiles)
                    #endif
                }
                    .id(browser.directory?.window?.version)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                HStack {
                    Text(verbatim: item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.name)
                        .accessibilityIdentifier("galleryTitle")
                    if let locate {
                        Button("在文件列表中显示", systemImage: "arrow.right.circle", action: locate)
                            .labelStyle(.iconOnly)
                            .help("在文件列表中显示")
                            .accessibilityIdentifier("fullSearchResult." + item.name)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            } else {
                Label("选择要预览的项目", systemImage: "photo")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("galleryEmpty")
            }
            Divider()
            ScrollView(.horizontal) {
                strip().padding(BrowserGridLayout.inset)
            }
            .frame(height: BrowserGridLayout.stripHeight + 2 * BrowserGridLayout.inset)
            .accessibilityIdentifier("galleryStrip")
        }
        #if os(macOS)
        .modifier(ImageEditorPresentation(browser: browser))
        .modifier(TextEditorPresentation(browser: browser))
        #endif
        // Keep the pane label and search container ID off individual previews.
        .accessibilityElement(children: .contain)
    }
}

/// Searching has its own lead result. Only the locate action changes the
/// directory selection or dismisses the sheet.
struct SearchGallery: View {
    let hits: [SearchHit]
    let browser: BrowserState
    let grid: BrowserGridLayout
    let locate: (SearchHit) -> Void
    @State private var focus: SearchHit.ID?
    @FocusState private var hasFocus: Bool

    var body: some View {
        let index = hits.firstIndex { $0.id == focus }
        let hit = index.map { hits[$0] }
        ScrollViewReader { proxy in
            BrowserGallery(item: hit.map(item), browser: browser, locate: { if let hit { locate(hit) } }) {
                LazyHStack(spacing: BrowserGridLayout.gap) {
                    ForEach(hits) { hit in
                        let item = item(hit)
                        let focused = focus == hit.id
                        Button {
                            focus = hit.id
                            hasFocus = true
                        } label: {
                            BrowserGridLabel(item: item, title: Text(item.name), grid: grid, browser: browser)
                                .padding(.horizontal, 6)
                                .frame(width: grid.cellWidth, height: grid.height)
                                .background(.tint.opacity(focused ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(hit.path)
                        .accessibilityIdentifier("galleryResult." + item.name)
                        .accessibilityAddTraits(focused ? .isSelected : [])
                        .id(hit.id)
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($hasFocus)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                let step = press.key == .leftArrow || press.key == .upArrow ? -1 : 1
                let next = index.map { $0 + step } ?? 0
                guard hits.indices.contains(next) else { return .handled }
                focus = hits[next].id
                proxy.scrollTo(hits[next].id)
                return .handled
            }
            .onKeyPress(.return) {
                guard let hit else { return .ignored }
                locate(hit)
                return .handled
            }
        }
    }

    private func item(_ hit: SearchHit) -> BrowserItem {
        LocalDirectorySource.item(FolioDirectoryEntry.with { $0.resource = hit.result.resource })
    }
}
