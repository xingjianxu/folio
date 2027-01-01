import SwiftUI

struct DeleteSheet: View {
    let browser: BrowserState
    @Bindable var confirmation: DeleteConfirmation

    var body: some View {
        let busy = confirmation.phase == .submitting
        let failed = confirmation.phase == .failed
        VStack(alignment: .leading, spacing: 14) {
            Text(confirmation.permanently ? "永久删除所选项目？" : "删除所选项目？").font(.headline)
            if !confirmation.trash.isEmpty {
                group(confirmation.trash, recoverable: true)
            }
            if !confirmation.permanent.isEmpty {
                group(confirmation.permanent, recoverable: false)
                if !confirmation.permanently {
                    Toggle("我确认永久删除以上 \(confirmation.permanent.count) 项", isOn: $confirmation.includePermanent)
                        .disabled(confirmation.phase != .ready)
                        .accessibilityIdentifier("includePermanentDelete")
                }
            }
            if let message = confirmation.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("deleteError")
            }
            HStack {
                if busy || confirmation.phase == .preparing {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button(failed ? "关闭" : "取消") { confirmation.cancel(in: browser) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                if failed {
                    if confirmation.pendingRequest != nil {
                        Button("查看已提交任务") {
                            Task { await confirmation.recover(in: browser, using: browser.localFiles?.actions) }
                        }
                    }
                } else {
                    Button(confirmation.confirmTitle, role: .destructive) {
                        Task { await confirmation.confirm(in: browser, using: browser.localFiles?.actions) }
                    }
                    .disabled(!confirmation.canConfirm)
                    .accessibilityIdentifier("confirmDelete")
                }
            }
        }
        .frame(width: 380)
        .padding(20)
        .interactiveDismissDisabled(busy)
        .task { await confirmation.prepare(in: browser, using: browser.localFiles?.actions) }
        .onChange(of: confirmation.matches(in: browser)) {
            if !confirmation.matches(in: browser) { confirmation.invalidate() }
        }
        .onDisappear { confirmation.cancel(in: browser) }
    }

    private func group(_ items: [BrowserItem], recoverable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let title = recoverable ? "移入废纸篓 · \(items.count) 项，可恢复" : "永久删除 · \(items.count) 项，无法恢复"
            Label(title, systemImage: recoverable ? "trash" : "exclamationmark.triangle.fill")
                .foregroundStyle(recoverable ? Color.primary : Color.red)
                .fontWeight(.semibold)
            if !recoverable {
                Text(confirmation.permanently ? "文件夹内的所有内容也会被永久删除。"
                                              : "这些项目不支持废纸篓。文件夹内的所有内容也会被删除。")
                    .font(.callout)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        Label {
                            Text(verbatim: item.name)
                        } icon: {
                            Image(item: item).fileIconSize()
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.name)
                    }
                }
            }
            .frame(height: CGFloat(min(items.count, 3)) * 22)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
