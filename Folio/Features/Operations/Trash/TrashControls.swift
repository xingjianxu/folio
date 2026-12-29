import SwiftUI

struct TrashControls: View {
    let browser: BrowserState
    let actions: TrashActions
    let volumes: [FolioTrashVolume]
    let refresh: () -> Void
    let close: () -> Void
    @State private var choosing = false
    @State private var folder: FolioResource?
    @State private var confirming = false

    private func run(_ operation: TrashActions.Operation) {
        guard let localFiles = browser.localFiles else { return }
        Task { await actions.run(operation, localFiles: localFiles, refresh: refresh) }
    }

    var body: some View {
        let entries = volumes.filter { !$0.hasError }.flatMap(\.entries)
        let selected = actions.selected(in: entries)
        let canMove = !selected.isEmpty && selected.allSatisfy {
            $0.resource.capabilities.delete && $0.resource.capabilities.read
        }
        let canEmpty = !entries.isEmpty && entries.allSatisfy { $0.resource.capabilities.delete }
        if let failure = actions.failure {
            Label(failure, systemImage: "exclamationmark.triangle")
                .lineLimit(2).help(failure)
                .accessibilityIdentifier("trash.failure")
        }
        if let conflict = actions.waiting?.conflicts.first {
            JobItemDetails(item: conflict)
        }
        HStack {
            if actions.unresolved != nil {
                Button("查询原请求") { run(.recover) }
            } else if actions.waiting != nil {
                Text("已有同名项目")
                Button("跳过") { run(.resolve(.skip)) }
                Button("保留双方") { run(.resolve(.keepBoth)) }
                    .accessibilityIdentifier("trash.keepBoth")
            } else {
                Button("还原到原位置") { run(.restore(selected, nil)) }
                    .accessibilityIdentifier("trash.restore")
                    .disabled(!canMove || !selected.allSatisfy(\.hasOriginal))
                Button("还原到…") {
                    folder = nil
                    choosing = true
                }
                .accessibilityIdentifier("trash.choose")
                .disabled(!canMove || browser.directory?.resource == nil)
                Button("清空废纸篓…", role: .destructive) {
                    guard let operations = browser.localFiles?.actions else { return }
                    Task {
                        await actions.prepareEmpty(entries, using: operations)
                        confirming = actions.pending != nil
                    }
                }
                .accessibilityIdentifier("trash.empty")
                .disabled(!canEmpty)
            }
            Spacer()
            if actions.busy { ProgressView().controlSize(.small) }
            Button("完成", action: close)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("trash.close")
        }
        .disabled(actions.busy)
        .alert("清空废纸篓？", isPresented: $confirming) {
            Button("取消", role: .cancel) { actions.cancelEmpty() }
            Button("永久删除", role: .destructive) { run(.empty) }
        } message: {
            let scope = volumes.count == 1 ? volumes[0].deviceName : "全部可访问设备"
            Text("将永久删除「\(scope)」中列出的 \(actions.pending?.items.count ?? 0) 项及其所有内容。此操作无法撤销。")
        }
        .sheet(isPresented: $choosing) {
            if let localFiles = browser.localFiles, let origin = browser.directory?.resource {
                VStack(alignment: .leading, spacing: 12) {
                    Text("将 \(selected.count) 项还原到…").font(.headline)
                    TransferFolderPicker(localFiles: localFiles, origin: origin, destination: $folder, allowOrigin: true)
                    Text(folder?.jobPath ?? "请选择文件夹").lineLimit(1).truncationMode(.middle)
                    HStack {
                        Spacer()
                        Button("取消") { choosing = false }.keyboardShortcut(.cancelAction)
                        Button("还原") {
                            guard let folder else { return }
                            choosing = false
                            run(.restore(selected, folder))
                        }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("trash.confirmRestore")
                        .disabled(folder?.capabilities.write != true)
                    }
                }
                .padding(20)
                .frame(width: 450)
            }
        }
    }
}
