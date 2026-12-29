import SwiftUI

struct GroupMoveReport: View {
    let job: FolioJobSnapshot
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.large) {
            Label("移入新文件夹 · " + job.stateDescription, systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(job.itemCounts).foregroundStyle(.secondary)
            if job.summary.state == .waiting {
                Text("请在后台任务中处理同名冲突。")
            }
            if job.hasFailure { Text(job.failure) }
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(job.items, id: \.index) { item in
                        Text(item.moveReport)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("groupMoveResult.\(item.index)")
                        Divider()
                    }
                }
            }
            .font(.callout)
            .frame(height: 232)
            HStack {
                Spacer()
                Button("关闭", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 360)
        .padding(20)
    }
}
