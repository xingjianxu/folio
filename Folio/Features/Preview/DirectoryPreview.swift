import SwiftUI

struct DirectoryPreviewSummary {
    let total: Int64
    let failures: Int
    let counts: [String: Int]
    let version: UInt64?

    /// Keep the preview bounded even for a million-entry directory. Only
    /// combine pages from the same listing and report the sample size.
    @MainActor
    static func load(_ reference: SavedResource, page: TransferSources.Page) async throws -> Self {
        let location = reference.location
        let query = DirectoryQuery(location: BrowserLocation(location), ascending: true, text: "", locate: false)
        var request = query.request(at: location, offset: 0, limit: Int32(DirectoryWindow.size))
        var counts: [String: Int] = [:]
        while true {
            try Task.checkCancellation()
            let result = try await page(request)
            guard reference.matches(result.directory), result.offset == request.window.offset,
                  !request.window.hasExpectedVersion ||
                    (result.hasVersion && result.version == request.window.expectedVersion) else {
                throw DirectoryFailure(.staleResult)
            }
            for entry in result.entries {
                let item = LocalDirectorySource.item(entry)
                let type = entry.resource.address.local.kind == .symlink ? "符号链接" : item.typeLabel
                counts[type, default: 0] += 1
            }
            request.window.offset += Int64(result.entries.count)
            if request.window.offset >= result.total || request.window.offset >= 4096 {
                return Self(total: result.total, failures: result.failures.count, counts: counts,
                            version: result.hasVersion ? result.version : nil)
            }
            guard result.hasVersion, !result.entries.isEmpty else { throw DirectoryFailure(.staleResult) }
            request.window.expectedVersion = result.version
        }
    }

    @MainActor
    func measure(_ reference: SavedResource, using localFiles: LocalDirectorySource,
                 policy: DirectorySizePolicies.Policy, refresh: Bool) async throws -> DirectorySizeStatus {
        guard refresh || policy != .manual else { return .unmeasured }
        var request = DirectorySizeQuery()
        request.location = reference.location
        request.policy = policy
        request.refresh = refresh
        guard let size = try await localFiles.measureDirectory(request) else { return .unmeasured }
        // Directory measurement uses a path. Do not attribute a replacement
        // directory's totals to the previously selected object.
        let query = DirectoryQuery(location: nil, ascending: true, text: "", locate: false)
        var check = query.request(at: reference.location, offset: 0, limit: 1)
        if let version { check.window.expectedVersion = version }
        let current = try await localFiles.page(for: check)
        guard reference.matches(current.directory) else { throw DirectoryFailure(.stale) }
        return .measured(size)
    }
}

struct DirectoryPreview: View {
    let reference: SavedResource
    let summary: DirectoryPreviewSummary
    let localFiles: LocalDirectorySource
    @State private var size = DirectorySizeStatus.measuring
    @State private var refresh = false

    var body: some View {
        let policy = DirectorySizePolicies.shared[reference.location.source]
        let sampled = summary.counts.values.reduce(0, +)
        let types = summary.counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("本层共 \(summary.total) 项").font(.headline)
                    .accessibilityIdentifier("previewDirectoryCount")
                if summary.failures > 0 {
                    Text("另有 \(summary.failures) 项读取失败").foregroundStyle(.secondary)
                }
                if sampled < summary.total {
                    Text("类型分布仅统计前 \(sampled) 项").foregroundStyle(.secondary)
                }
                ForEach(types.prefix(8), id: \.key) { type, count in
                    HStack {
                        Text(verbatim: type).lineLimit(1)
                        Spacer()
                        Text("\(count) 项").monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("previewDirectoryType." + type)
                }
                if types.count > 8 {
                    Text("其他 \(types.dropFirst(8).reduce(0) { $0 + $1.value }) 项")
                }
                Divider()
                HStack {
                    Text("含子目录的空间占用").font(.headline)
                    Spacer(minLength: 0)
                    DirectorySizePolicyMenu(source: reference.location.source)
                        .accessibilityIdentifier("previewSizeSettings")
                }
                ForEach(size.details, id: \.self) { line in
                    Text(verbatim: line).foregroundStyle(.secondary)
                }
                if size == .unmeasured {
                    Button("计算占用") { refresh = true }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .task(id: refresh) {
            size = .measuring
            let result: DirectorySizeStatus
            do {
                result = try await summary.measure(reference, using: localFiles, policy: policy, refresh: refresh)
            } catch {
                result = .unreadable(error.localizedDescription)
            }
            if !Task.isCancelled { size = result }
        }
    }
}
