import SwiftUI

/// A secondary name filter never edits the saved search draft, starts a
/// different query or keeps stale hits after the folder becomes unavailable.
@MainActor @Observable
final class SearchResultDisplay: FileViewTarget {
    let viewSource: FileViewSource?
    var namedViewID: UUID?
    var ordinaryView: FileViewConfiguration?
    var viewConfiguration = FileViewConfiguration()
    var temporaryCanvas = FileCanvas()
    var viewKind: FileViewKind {
        get { viewConfiguration.kind }
        set { viewConfiguration.kind = newValue }
    }
    var iconSize: GridIconSize? {
        get { viewConfiguration.iconSize }
        set { viewConfiguration.iconSize = newValue }
    }
    var canSwitchViews: Bool { true }
    var canSaveView: Bool { true }

    init(source: FileViewSource?) {
        viewSource = source
    }

    func applyViewConfiguration(_ configuration: FileViewConfiguration, for source: FileViewSource) -> Bool {
        guard source == viewSource else { return false }
        viewConfiguration = configuration
        return true
    }

    func visibleHits(_ hits: [SearchHit]) -> [SearchHit] {
        let text = viewConfiguration.filter.text
        guard !text.isEmpty else { return hits }
        return hits.filter { $0.result.resource.displayName.localizedStandardContains(text) }
    }
}

struct SavedSearchResults<Content: View>: View {
    @State private var display: SearchResultDisplay
    let hits: [SearchHit]
    let content: ([SearchHit], SearchResultDisplay) -> Content

    init(source: FileViewSource, hits: [SearchHit], initialView: NamedFileView? = nil,
         content: @escaping ([SearchHit], SearchResultDisplay) -> Content) {
        let display = SearchResultDisplay(source: source)
        if let initialView {
            display.ordinaryView = display.viewConfiguration
            display.namedViewID = initialView.id
            display.viewConfiguration = initialView.configuration
        }
        _display = State(initialValue: display)
        self.hits = hits
        self.content = content
    }

    var body: some View {
        let visible = display.visibleHits(hits)
        HStack {
            BrowserViewMenu(browser: display, identifier: "searchViewMenu")
            TextField("筛选结果文件名", text: $display.viewConfiguration.filter.text)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("searchViewFilter")
            if !display.viewConfiguration.filter.text.isEmpty {
                Text("显示 \(visible.count) 项")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("清除筛选", systemImage: "xmark.circle.fill") {
                    display.viewConfiguration.filter.text = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        }
        if let views = BrowserViews(browser: display), views.showsBar {
            BrowserViewBar(views: views)
        }
        content(visible, display)
    }
}
