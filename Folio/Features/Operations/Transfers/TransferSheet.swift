import SwiftUI

/// Both sources use the same destination picker and final selection checks.
/// Each plan owns its own immutable input and revalidation rules.
@MainActor
protocol TransferPlan {
    var kind: TransferKind { get }
    var localFiles: LocalDirectorySource? { get }
    var count: Int { get }
    var summary: String { get }
    var origin: String { get }
    var fixedDestination: FolioResource? { get }
    var pickerOrigin: FolioResource? { get }
    var allowPickerOrigin: Bool { get }
    func problem(destination: FolioResource?) -> String?
    func submit(to destination: FolioResource, timing: TransferTiming) async throws
}

extension PaneTransfer: TransferPlan {
    var localFiles: LocalDirectorySource? { source.localFiles }
    var count: Int { selection.count }
    var summary: String { selection.description }
    var origin: String {
        let parents = selection.origins
        return parents.count == 1 ? BreadcrumbPath(location: parents[0].transferLocation).text
            : "\(parents.count) 个文件夹"
    }
    var pickerOrigin: FolioResource? { target == nil ? selection.origin : nil }
    var allowPickerOrigin: Bool { !selection.origins.contains { $0.id == selection.origin.id } }
}

struct TransferSheet: View {
    let transfer: any TransferPlan
    @Environment(\.dismiss) private var dismiss
    @State private var pickedFolder: FolioResource?
    @State private var timing: TransferTiming = .deferred
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        let destination = transfer.fixedDestination ?? pickedFolder
        let reason = transfer.problem(destination: destination)
        let localFiles = transfer.localFiles
        let canConfirm = reason == nil && failure == nil
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("\(transfer.kind.title) \(transfer.count) 项", systemImage: transfer.kind.symbol)
                    .font(.headline)
                    .fixedSize()
                    .accessibilityLabel("\(transfer.kind.title) \(transfer.count) 项")
                    .accessibilityIdentifier("transferTitle")
                Text(verbatim: transfer.summary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            if transfer.kind == .createSymlink, let pane = transfer as? PaneTransfer {
                if pane.selection.items.count == 1, let item = pane.selection.items.first {
                    linkPaths(for: item, in: destination)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(pane.selection.items) { item in
                                linkPaths(for: item, in: destination)
                                Divider()
                            }
                        }
                    }
                    .frame(height: transfer.pickerOrigin == nil ? 236 : 112)
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    path("源", transfer.origin, identifier: "transferOrigin")
                    path("目标", destination.map { BreadcrumbPath(location: $0.transferLocation).text } ?? "待选择",
                         identifier: "transferDestination")
                }
            }
            if let origin = transfer.pickerOrigin, let localFiles {
                TransferFolderPicker(localFiles: localFiles, origin: origin, destination: $pickedFolder,
                                     allowOrigin: transfer.allowPickerOrigin)
                    .disabled(busy)
                    .onChange(of: pickedFolder) { failure = nil }
            }
            if transfer.kind == .createSymlink {
                Text("原件保留在原处。目标中已有同名项目时，该项创建失败，不会覆盖。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("同名冲突", selection: $timing) {
                    Text("延迟处理，先完成其他项目").tag(TransferTiming.deferred)
                    Text("操作前扫描，统一决定").tag(TransferTiming.preScan)
                    Text("遇到冲突时暂停").tag(TransferTiming.pauseOnConflict)
                }
                .disabled(busy)
                .accessibilityIdentifier("conflictTiming")
            }
            if let message = failure ?? reason {
                Label(message, systemImage: failure == nil && destination == nil ? "info.circle" : "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("transferMessage")
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                Button(transfer.kind.title) {
                    guard !busy else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            guard let destination else { return }
                            try await transfer.submit(to: destination, timing: timing)
                            dismiss()
                        } catch {
                            failure = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || !canConfirm)
                .accessibilityIdentifier("confirmTransfer")
            }
        }
        .font(.body)
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private func linkPaths(for item: BrowserItem, in destination: FolioResource?) -> some View {
        if let original = item.resource?.address.local.path, let name = original.split(separator: 0x2F).last {
            let link = destination.map {
                let folder = $0.address.local.path
                return String(decoding: folder + (folder.last == 0x2F ? Data() : Data([0x2F])) + name, as: UTF8.self)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                path("原件", String(decoding: original, as: UTF8.self), identifier: "transferOrigin")
                path("链接", link ?? "待选择", identifier: "transferDestination")
            }
        }
    }

    private func path(_ label: String, _ text: String, identifier: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .truncationMode(.middle)
                .help(text)
                .textSelection(.enabled)
                .accessibilityIdentifier(identifier)
        }
    }
}
