import SwiftUI

struct TrashBrowser: View {
    let browser: BrowserState
    @Environment(\.dismiss) private var dismiss
    @State private var listing: TrashListing?
    @State private var device: Data?
    @State private var failure: String?
    @State private var actions = TrashActions()
    @State private var refresh = UUID()

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("废纸篓", systemImage: "trash").font(.headline)
                Spacer()
                if let listing, !listing.volumes.isEmpty {
                    Picker("设备", selection: $device) {
                        Text("全部设备").tag(nil as Data?)
                        ForEach(listing.volumes, id: \.deviceID) { volume in
                            Text(volume.deviceName).tag(Optional(volume.deviceID))
                        }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("trash.device")
                }
                Button {
                    refresh = UUID()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("trash.refresh")
            }
            .disabled(actions.busy)
            Group {
                if let failure {
                    ContentUnavailableView("无法读取废纸篓", systemImage: "exclamationmark.triangle",
                                           description: Text(failure))
                } else if let listing {
                    content(listing)
                } else {
                    ProgressView("正在读取废纸篓…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(actions.busy)
            TrashControls(browser: browser, actions: actions,
                          volumes: listing?.filtered(by: device) ?? []) {
                refresh = UUID()
            } close: { dismiss() }
        }
        .padding(20)
        .frame(width: 560, height: 380)
        .interactiveDismissDisabled(actions.busy)
        .onChange(of: device) { actions.selection = [] }
        .task(id: refresh) { await load() }
    }

    private func load() async {
        actions.selection = []
        listing = nil
        failure = nil
        guard let localFiles = browser.localFiles, let source = browser.currentLocation?.fileLocation?.source else {
            failure = "此位置不支持废纸篓。"
            return
        }
        do {
            let result = try await localFiles.listTrash(for: source)
            guard !Task.isCancelled else { return }
            if result.filtered(by: device).isEmpty { device = nil }
            listing = result
        } catch {
            guard !Task.isCancelled else { return }
            failure = (error as? DirectoryFailure)?.message ?? "无法读取废纸篓，请检查访问权限。"
        }
    }

    @ViewBuilder
    private func content(_ listing: TrashListing) -> some View {
        if listing.volumes.isEmpty {
            ContentUnavailableView("此来源不支持废纸篓", systemImage: "trash.slash",
                                   description: Text("删除项目将永久移除。"))
        } else {
            @Bindable var actions = actions
            List(selection: $actions.selection) {
                ForEach(listing.filtered(by: device), id: \.deviceID) { volume in
                    Section(volume.deviceName) {
                        if let message = volume.limitation {
                            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        } else if volume.entries.isEmpty {
                            Text("废纸篓为空").foregroundStyle(.secondary)
                        }
                        ForEach(volume.entries, id: \.resource.id) { entry in
                            row(entry).tag(entry.resource.id)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ entry: FolioTrashEntry) -> some View {
        let item = entry.resource
        let path = entry.originalPath ?? "未知"
        let size = item.hasSizeBytes ? item.sizeBytes.formatted(.byteCount(style: .file)) : "未知"
        let date = entry.deletedAt?.formatted(date: .numeric, time: .shortened) ?? "未知"
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(localResource: item).fileIconSize()
                Text(verbatim: item.displayName).lineLimit(1).truncationMode(.middle).help(item.displayName)
                Spacer()
                Text("大小 \(size)").foregroundStyle(.secondary)
            }
            Text("原路径 \(path)").lineLimit(1).truncationMode(.middle).help(path)
                .font(.callout).foregroundStyle(.secondary)
            Text("删除时间 \(date)").font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
