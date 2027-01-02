import SwiftUI

/// Copy placeholders never enter BrowserItem or address-based selection.
struct CopyPlaceholderVisit {
    private var enteredAt: Date?
    private var failures: [URL: (jobID: String, target: CopyTarget)] = [:]

    mutating func rows(in folder: FolioLocation?, enteredAt: Date, jobs: [FolioJobSnapshot]) -> [CopyTarget] {
        if self.enteredAt != enteredAt {
            self.enteredAt = enteredAt
            failures.removeAll()
        }
        guard let folder, case let .local(local)? = folder.address.value, local.kind == .directory else { return [] }
        let copyJobs = jobs.filter { $0.summary.kind == .copy && $0.summary.instanceID == folder.source.instanceID }
        let cancelled = Set(copyJobs.filter { $0.summary.state == .cancelled }.map(\.summary.jobID))
        let requests = Set(copyJobs.map(\.summary.requestID))
        func wasRetried(_ jobID: String) -> Bool { requests.contains("retry-" + jobID) }
        failures = failures.filter { !cancelled.contains($0.value.jobID) && !wasRetried($0.value.jobID) }

        var active: [URL: CopyTarget] = [:]
        for job in copyJobs where job.summary.state != .cancelled {
            for target in job.copyTargets ?? [] {
                guard LocalFiles.path(of: target.url.deletingLastPathComponent()) == local.path else { continue }
                switch target.status {
                case .failed(let date, _):
                    guard date >= enteredAt, !wasRetried(job.summary.jobID) else { continue }
                    if let previous = failures[target.url], case .failed(let otherDate, _) = previous.target.status,
                       otherDate > date { continue }
                    failures[target.url] = (job.summary.jobID, target)
                case .waiting, .copying, .verifying:
                    if let existing = active[target.url] {
                        let incomingActive: Bool
                        switch target.status {
                        case .copying, .verifying: incomingActive = true
                        default: incomingActive = false
                        }
                        guard case .waiting = existing.status, incomingActive else { continue }
                    }
                    active[target.url] = target
                }
            }
        }
        for url in active.keys { failures.removeValue(forKey: url) }
        let rows = Array(active.values) + failures.values.map(\.target)
        return rows.sorted { $0.url.absoluteString < $1.url.absoluteString }
    }
}

struct CopyPlaceholderCell: View {
    let target: CopyTarget
    let field: FileTableColumn.Field
    let browser: BrowserState
    let metrics: FolioRowMetrics
    @Environment(\.folioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch field {
        case .name:
            HStack(spacing: FolioVisualStyle.Spacing.small) {
                if browser.selectionMode.separatesFocus {
                    Color.clear.frame(width: BrowserListLayout.selectionControlWidth)
                }
                if browser.outlineEnabled {
                    Color.clear.frame(width: FileDisclosure.width + FolioVisualStyle.Spacing.small)
                }
                Group {
                    if target.isDirectory { Image(directoryAt: nil).fileIconSize(metrics.fileIconSize) }
                    else { Image(fileNamed: target.name).fileIconSize(metrics.fileIconSize) }
                }
                Text(verbatim: target.name).lineLimit(1).truncationMode(.middle)
            }
            .padding(.leading, 3)
            .font(theme.metadataFont)
            .foregroundStyle(.secondary)
            .opacity(0.65)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(target.name)
            .accessibilityValue(statusLabel)
            .accessibilityIdentifier("copyPlaceholder." + target.name)
        case .file(.standard(.size)):
            size.frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("copyStatus." + target.name)
        default:
            EmptyView()
        }
    }

    private var statusLabel: String {
        switch target.status {
        case .waiting: "等待复制"
        case .copying: "正在复制"
        case .verifying: "校验中"
        case .failed: "复制失败"
        }
    }

    @ViewBuilder private var size: some View {
        let diameter = min(14, metrics.rowHeight - 2)
        switch target.status {
        case .failed(_, let reason):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: diameter))
                .foregroundStyle(.red)
                .help(reason.isEmpty ? statusLabel : reason)
                .accessibilityLabel(statusLabel)
        case .waiting:
            ring(nil).frame(width: diameter, height: diameter).accessibilityLabel(statusLabel)
        case .copying(let fraction), .verifying(let fraction):
            Group {
                if let fraction {
                    ring(fraction)
                } else if reduceMotion {
                    ring(0.25)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: diameter, height: diameter)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(statusLabel)
            .accessibilityValue((fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) }) ?? "")
        }
    }

    private func ring(_ fraction: Double?) -> some View {
        ZStack {
            Circle().strokeBorder((fraction == nil ? Color.secondary : Color.accentColor).opacity(0.32), lineWidth: 2)
            if let fraction, fraction > 0 {
                Circle().inset(by: 1).trim(from: 0, to: fraction)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}
