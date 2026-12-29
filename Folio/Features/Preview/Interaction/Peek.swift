import SwiftUI

/// A Peek uses the ordinary browser and its view-owned tasks. Only the
/// presentation is temporary. Commands and drops see the same live result.
enum Peek {
    case folder(BrowserLocation, SavedResource?)
    case file(BrowserItem.ID)

    init?(_ parent: BrowserState) {
        guard parent.viewSource != nil, parent.requestID == nil, parent.failedLocation == nil,
              parent.errorMessage == nil, parent.filterError == nil, parent.pendingSelection == nil,
              !parent.isOpening, parent.selectionMode.separatesFocus || parent.selectedIDs.count == 1,
              let item = parent.focusedItem else { return nil }
        switch item.kind {
        case .directory:
            guard let link = BrowserColumnLink(parent, items: [item]) else { return nil }
            if let resource = item.resource {
                guard let reference = try? SavedResource(resource) else { return nil }
                self = .folder(link.destination, reference)
            } else {
                self = .folder(link.destination, nil)
            }
        case .file, .application:
            if parent.isLive {
                guard let resource = item.resource, resource.capabilities.read,
                      resource.id.source == parent.currentLocation?.fileLocation?.source,
                      resource.address.local.kind == .file ||
                        (resource.browserKind == .application && resource.capabilities.list) else { return nil }
            }
            self = .file(item.id)
        }
    }

    func open(in parent: BrowserState) -> BrowserState {
        switch self {
        case .folder(let destination, let expected):
            return BrowserState(columnOf: parent, loading: destination, expected: expected)
        case .file(let id):
            let child = BrowserState(columnOf: parent)
            // Only carry the previewed file if explicitly selected. In checkbox
            // and professional mode a focused row alone grants no selection.
            child.select(parent.isSelected(id) ? [id] : [], focus: id, record: false)
            child.viewKind = .gallery
            child.namedViewID = nil
            child.ordinaryView = nil
            child.revealID = id
            return child
        }
    }
}

struct PeekBar: View {
    let pane: PaneState
    let layout: PaneLayout

    var body: some View {
        HStack(spacing: 8) {
            Button("关闭临时展开", systemImage: "xmark.circle.fill") {
                layout.activate(pane)
                pane.selectedTab.closePeek()
            }
            .help("关闭临时展开")
            .accessibilityIdentifier("closePeek")
            Text("临时展开").fontWeight(.medium).fixedSize()
            Text(pane.selectedTab.permanentBrowser.focusedItem.map { "关闭后返回「\($0.name)」" } ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                Button("转为面板", systemImage: "rectangle.split.2x1") {
                    layout.promotePeek(in: pane, to: .pane)
                }
                .help("转为面板")
                .accessibilityIdentifier("peekToPane")
                Button("转为位置标签", systemImage: "plus.square.on.square") {
                    layout.promotePeek(in: pane, to: .tab)
                }
                .help("转为位置标签")
                .accessibilityIdentifier("peekToTab")
            }
            .disabled(!pane.selectedTab.canPromotePeek)
        }
        .font(.callout)
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.bar)
    }
}
