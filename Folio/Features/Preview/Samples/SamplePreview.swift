/// The list keeps its selection and scroll position while the preview browses a snapshot.
struct SamplePreview: Identifiable {
    enum Content: Equatable {
        case note(String, String)
        case landscape(Landscape)
        case unavailable
    }

    enum Landscape {
        case sunrise, dusk, lake
    }

    let id: BrowserItem.ID
    let items: [BrowserItem]
    private(set) var index: Int

    init?(browser: BrowserState, focus: BrowserItem.ID? = nil) {
        let visible = browser.visibleItems
        guard let focus = focus ?? browser.focusedID,
              let index = visible.firstIndex(where: { $0.id == focus }) else { return nil }
        self.id = focus
        self.items = visible
        self.index = index
    }

    var item: BrowserItem { items[index] }

    var content: Content { Self.content(for: item) }

    static func content(for item: BrowserItem) -> Content {
        switch item.id {
        case "notes": .note("旅行随记", "清晨沿着湖岸走到山脚。日出时，第一束光落在远处的山脊上。")
        case "project-notes": .note("画册计划", "挑选封面照片，核对内页顺序，导出印刷稿。")
        case "photo-2": .landscape(.sunrise)
        case "photo-10": .landscape(.dusk)
        case "travel-photo": .landscape(.lake)
        default: .unavailable
        }
    }

    mutating func move(by step: Int) {
        let next = index + step
        if items.indices.contains(next) { index = next }
    }
}
