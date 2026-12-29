import SwiftUI

struct SelectionModePicker: View {
    let pane: PaneState

    var body: some View {
        Picker("选择模式", selection: Binding(
            get: { pane.selectionOverride },
            set: {
                pane.selectionOverride = $0
                pane.browser.listFocusRequest = UUID()
            }
        )) {
            Text("跟随空间（\(pane.spaceSelectionMode.title)）").tag(BrowserSelectionMode?.none)
            ForEach(BrowserSelectionMode.allCases, id: \.self) { mode in
                Text(mode.title).tag(Optional(mode))
            }
        }
        .labelsHidden()
        .pickerStyle(.inline)
        Divider()
        Text("专业选择 · 空格切换选中，⇧空格快速查看")
        Text("上下拖动行首圆圈可连续划选")
    }
}
