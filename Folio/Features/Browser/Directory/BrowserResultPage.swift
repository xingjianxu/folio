import SwiftUI

/// Display a complete page within the existing browser block cache. Never
/// mistake the arbitrary set of prefetched rows for the entire result.
struct BrowserResultPage<Content: View>: View {
    let browser: BrowserState
    let items: [BrowserItem]
    let loadingTitle: LocalizedStringKey
    @ViewBuilder let content: ([BrowserItem]) -> Content

    @State private var page: Int?

    private struct Page: Equatable {
        let version: UInt64
        let range: Range<Int>
        let request: UUID?
    }

    var body: some View {
        if browser.presentedKind != .list, let window = browser.directory?.window {
            let limit = DirectoryWindow.selectionLimit
            let anchor = browser.arrangementAnchor.flatMap(window.index) ?? window.initialRow
            let first = min(page ?? anchor / limit, max(0, (window.total - 1) / limit)) * limit
            let range = first..<min(first + limit, window.total)
            let ids = Set(range.compactMap { window[$0]?.id })
            if window.total > limit {
                HStack {
                    Button("上一页") { page = first / limit - 1 }.disabled(first == 0)
                    Text("\(first + 1)–\(range.upperBound) / \(window.total)").monospacedDigit()
                    Button("下一页") { page = first / limit + 1 }.disabled(range.upperBound == window.total)
                }
                .controlSize(.small).padding(4)
            }
            if ids.count == range.count {
                content(items.filter { ids.contains($0.id) })
            } else {
                ProgressView(loadingTitle)
                    .task(id: Page(version: window.version, range: range, request: browser.requestID)) {
                        browser.showRows(range)
                    }
            }
        } else {
            content(items)
        }
    }
}
