import SwiftUI
import UniformTypeIdentifiers

struct InspectorRelinkButton: View {
    var folioID: String?
    let client: InspectorRelinkClient
    let visibleResources: [FolioResource]
    var onConfirmed: (FolioInspectorRelationTarget) -> Void = { _ in }
    let open: (FolioInspectorRelationTarget) -> Bool
    @State private var showing = false

    var body: some View {
        Button("重新关联丢失的文件…", systemImage: "link.badge.plus") { showing = true }
            .buttonStyle(.borderless)
            .accessibilityIdentifier(folioID == nil ? "inspectorRelinkList" : "inspectorRelinkReference")
            .sheet(isPresented: $showing) {
                InspectorRelinkSheet(
                    folioID: folioID, client: client, visibleResources: visibleResources,
                    onConfirmed: onConfirmed, open: open
                )
            }
    }
}

private struct InspectorRelinkSheet: View {
    let folioID: String?
    let client: InspectorRelinkClient
    let visibleResources: [FolioResource]
    let onConfirmed: (FolioInspectorRelationTarget) -> Void
    let open: (FolioInspectorRelationTarget) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var records: [FolioPendingRelinkRecord] = []
    @State private var next: String?
    @State private var original: FolioPendingRelinkRecord?
    @State private var candidates: [FolioRelinkCandidate] = []
    @State private var selected: FolioRelinkCandidate?
    @State private var confirmed: FolioInspectorRelationTarget?
    @State private var includeFingerprint = false
    @State private var showingFilePicker = false
    @State private var working = false
    @State private var committing = false
    @State private var previewTask: Task<Void, Never>?
    @State private var error: String?

    private var currentCandidates: [FolioResource] {
        guard let original else { return [] }
        let location = original.lastLocation
        return visibleResources.filter { resource in
            guard resource.id.source == location.source,
                  resource.capabilities.read,
                  case let .local(address) = resource.address.value,
                  address.kind == location.address.local.kind else { return false }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重新关联丢失的文件").font(.headline)
            if let confirmed {
                Text("已将原引用关联到 \(confirmed.name)")
                    .accessibilityIdentifier("relinkSuccess")
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let original {
                            review(original)
                        } else {
                            referenceList
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("relinkError")
            }
            if working { ProgressView().controlSize(.small) }
            HStack {
                Button(confirmed == nil ? "取消" : "完成") { dismiss() }
                    .accessibilityIdentifier("relinkClose")
                    .disabled(committing)
                Spacer()
                if let confirmed {
                    Button("打开关联位置") {
                        if open(confirmed) { dismiss() } else { error = "关联位置当前无法打开" }
                    }
                    .accessibilityIdentifier("relinkOpen")
                    .buttonStyle(.borderedProminent)
                } else if let original {
                    Button("确认重新关联") { apply(original) }
                        .accessibilityIdentifier("relinkConfirm")
                        .buttonStyle(.borderedProminent)
                        .disabled(selected == nil || working)
                }
            }
        }
        .padding()
        .frame(width: 500, height: 365)
        .task { await load() }
        .onDisappear {
            previewTask?.cancel()
            if let confirmed { onConfirmed(confirmed) }
        }
        .fileImporter(
            isPresented: $showingFilePicker,
            allowedContentTypes: original?.lastLocation.address.local.kind == .directory ? [.folder] : [.item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                guard let original else { return }
                do {
                    let locations = try urls.map {
                        try client.location(for: $0, kind: original.lastLocation.address.local.kind)
                    }
                    startInspection(locations, for: original)
                } catch {
                    self.error = describe(error)
                }
            case let .failure(error):
                self.error = describe(error)
            }
        }
    }

    @ViewBuilder
    private var referenceList: some View {
        if records.isEmpty, !working, error == nil {
            Text("暂无待重新关联的引用").foregroundStyle(.secondary)
        }
        ForEach(records, id: \.folioID) { record in
            Button(pathText(record.lastLocation)) { choose(record) }
                .buttonStyle(.link)
        }
        if let next {
            Button("显示更多引用") { Task { await load(after: next) } }
                .disabled(working)
        }
    }

    private func review(_ original: FolioPendingRelinkRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if folioID == nil {
                Button("返回待关联引用") { self.original = nil }
                    .buttonStyle(.borderless)
                    .disabled(working)
            }
            Text("原位置").font(.subheadline.bold())
            Text(pathText(original.lastLocation)).textSelection(.enabled)
                .accessibilityIdentifier("relinkOriginalPath")
            hints(original.hints)
            Divider()
            HStack {
                Text(candidates.isEmpty ? "候选" : "候选（\(candidates.count)）")
                    .font(.subheadline.bold())
                Spacer()
                Menu("添加候选") {
                    Button("选择其他位置…") { showingFilePicker = true }
                    ForEach(currentCandidates, id: \.id) { resource in
                        Button(resource.displayName) {
                            if let location = resource.transferLocation.fileLocation {
                                startInspection([location], for: original)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("relinkAddCandidate")
                .disabled(working)
            }
            if original.lastLocation.address.local.kind == .file {
                Toggle("读取候选的内容指纹", isOn: $includeFingerprint)
                    .accessibilityIdentifier("relinkFingerprint")
                    .disabled(working)
            }
            ForEach(candidates, id: \.resource.id) { candidate in
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        selected = candidate
                    } label: {
                        Label(candidate.resource.displayName,
                              systemImage: selected == candidate ? "largecircle.fill.circle" : "circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("relinkCandidate.\(candidate.resource.displayName)")
                    let location = candidate.resource.transferLocation.fileLocation
                    if let location { Text(pathText(location)).textSelection(.enabled) }
                    hints(candidate.hints)
                    if candidate.hints.hasContentSha256, original.hints.hasContentSha256 {
                        Text(candidate.hints.contentSha256 == original.hints.contentSha256
                             ? "与原记录的内容指纹一致" : "与原记录的内容指纹不同")
                            .font(.caption)
                    }
                }
                .padding(.vertical, 4)
                Divider()
            }
        }
    }

    private func hints(_ hints: FolioRelinkHints) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if hints.hasSizeBytes {
                Text("大小  \(ByteCountFormatter.string(fromByteCount: Int64(clamping: hints.sizeBytes), countStyle: .file))")
            }
            if hints.hasModifiedNs {
                Text("修改时间  \(Date(timeIntervalSince1970: Double(hints.modifiedNs) / 1_000_000_000).formatted())")
            }
            if hints.hasContentSha256 {
                Text(hints.contentSha256.map { String(format: "%02x", $0) }.joined())
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("relinkDigest")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func load(after: String? = nil) async {
        working = true
        defer { working = false }
        do {
            let result = try await client.list(folioID: folioID, after: after)
            try Task.checkCancellation()
            records += result.records
            next = result.hasNextAfterFolioID ? result.nextAfterFolioID : nil
            if folioID != nil, let record = result.records.first { choose(record) }
        } catch where !Task.isCancelled {
            self.error = describe(error)
        } catch {}
    }

    private func choose(_ record: FolioPendingRelinkRecord) {
        original = record
        candidates = []
        selected = nil
        includeFingerprint = false
        error = nil
    }

    private func startInspection(_ locations: [FolioLocation], for original: FolioPendingRelinkRecord) {
        guard !working else { return }
        working = true
        previewTask = Task { await inspect(locations, for: original) }
    }

    private func inspect(_ locations: [FolioLocation], for original: FolioPendingRelinkRecord) async {
        defer {
            working = false
            previewTask = nil
        }
        error = nil
        var failures: [String] = []
        for location in locations {
            do {
                let candidate = try await client.inspect(location, for: original, fingerprint: includeFingerprint)
                try Task.checkCancellation()
                if selected?.resource.id == candidate.resource.id { selected = nil }
                candidates.removeAll { $0.resource.id == candidate.resource.id }
                candidates.append(candidate)
            } catch {
                if Task.isCancelled { return }
                failures.append("\(pathText(location))  \(describe(error))")
            }
        }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }

    private func apply(_ original: FolioPendingRelinkRecord) {
        guard let selected, !working else { return }
        working = true
        committing = true
        error = nil
        Task {
            defer {
                working = false
                committing = false
            }
            do {
                let result = try await client.confirm(selected, for: original)
                confirmed = result
            } catch {
                self.error = describe(error)
            }
        }
    }

    private func pathText(_ location: FolioLocation) -> String {
        String(decoding: location.address.local.path, as: UTF8.self)
    }

    private func describe(_ error: any Error) -> String {
        error.localizedDescription
    }
}
