import SwiftUI

struct BrowserSummary {
    let visibleCount: Int
    let selectedItems: [BrowserItem]
    let selectedCount: Int
    private let size: BrowserSizeSummary
    var knownBytes: Int64? { size.knownBytes }
    var unknownCount: Int { size.unknownCount }

    init(browser: BrowserState) {
        let visible = browser.visibleItems
        let selected = browser.selectedItems(in: visible)
        visibleCount = browser.outlineCount
        selectedItems = selected
        selectedCount = browser.selectedCount
        if browser.resultSelection != nil {
            size = BrowserSizeSummary(items: [], sizes: browser.directorySizes, count: selectedCount)
        } else {
            size = BrowserSizeSummary(items: selected.isEmpty ? visible : selected,
                                      sizes: browser.directorySizes, flat: browser.flatOptions != nil,
                                      count: selected.isEmpty ? visibleCount : selected.count)
        }
    }

    var sizeDescription: String { size.sizeDescription }
}

struct VolumeUsage {
    let address: FolioAddress
    let total: Int
    let used: Int

    init?(address: FolioAddress, total: Int, available: Int) {
        guard total > 0, (0...total).contains(available) else { return nil }
        self.address = address
        self.total = total
        used = total - available
    }

    @concurrent
    static func read(at address: FolioAddress) async -> Self? {
        do {
            let url = try LocalFiles.url(address)
            // An offline mount point can still exist on the host volume.
            let mount = try NetworkVolumes.check(url)
            let values = try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
            guard try NetworkVolumes.check(url) == mount,
                  let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity else { return nil }
            return Self(address: address, total: total, available: available)
        } catch {
            return nil
        }
    }

    var text: String {
        let style = ByteCountFormatStyle(style: .file)
        return "\(Int64(used).formatted(style)) / \(Int64(total).formatted(style))"
    }
}

struct BrowserStatusSummary {
    let counts: String
    let detail: String

    init(list: BrowserState, address: FolioAddress?, usage: VolumeUsage?) {
        let total = "共 \(list.outlineCount) 项"
        let selected = list.selectedCount
        counts = selected > 0 ? "\(total) · 已选 \(selected) 项目" : total
        // The view can render a new location before SwiftUI restarts its task.
        if let usage, usage.address == address {
            detail = "\(counts) · \(usage.text)"
        } else {
            detail = counts
        }
    }
}

private struct BrowserStatusText: View {
    let list: BrowserState
    let address: FolioAddress?
    @State private var usage: VolumeUsage?

    var body: some View {
        let summary = BrowserStatusSummary(list: list, address: address, usage: usage)
        ViewThatFits(in: .horizontal) {
            Text(summary.detail).fixedSize()
            Text(summary.counts)
        }
        .lineLimit(1)
        .accessibilityLabel(summary.detail)
        .accessibilityIdentifier("browserSummary")
        .help(summary.detail)
        .task(id: address) {
            usage = nil
            guard let address, case .local = address.value else { return }
            while !Task.isCancelled {
                let result = await VolumeUsage.read(at: address)
                guard !Task.isCancelled else { return }
                usage = result
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

struct BrowserStatusBar: View {
    @Environment(\.folioTheme) private var theme
    let context: CommandContext
    let jobs: JobMonitor
    let panel: BottomPanel
    private var browser: BrowserState { context.browser }

    var body: some View {
        let address = browser.archive?.file.address ?? browser.currentLocation?.fileLocation?.address
        HStack(spacing: 0) {
            BrowserStatusText(list: context.displayedList, address: address)
            Spacer(minLength: FolioVisualStyle.Spacing.medium)
            if let layout = context.layout, layout.targetPane != nil || layout.lockedTargetID != nil {
                TargetStatus(layout: layout, context: context)
                if browser.isLive {
                    Divider().frame(height: 14).padding(.horizontal, FolioVisualStyle.Spacing.medium)
                }
            }
            HStack(spacing: 10) {
                if let layout = context.layout, layout.panes.count == 1 {
                    PaneRoleView(layout: layout, pane: layout.activePane)
                        .menuIndicator(.hidden)
                        // A borderless menu keeps an extra trailing inset even with its indicator hidden.
                        .padding(.trailing, -4)
                        .tint(layout.lockedTargetProblem == nil ? .secondary : theme.accent)
                }
                if browser.isLive, SettingsStore.shared.active[.statusBarTagRules] == .flag(true) {
                    TagRuleButton(browser: browser)
                }
                if browser.isLive, let layout = context.layout {
                    let title = panel.showsTerminal ? "收起终端" : "显示终端"
                    Button(title, systemImage: panel.showsTerminal ? "terminal.fill" : "terminal") {
                        panel.toggle(in: layout)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(panel.showsTerminal ? Color.accentColor : .secondary)
                    .disabled(panel.selected == nil && !panel.canStart(in: layout))
                    .help(SettingsStore.shared.active.hint(title, for: .window(.terminal)))
                    .accessibilityIdentifier("toggleTerminal")
                }
                if browser.isLive {
                    ShelfButton(browser: browser)
                    JobStatusButton(monitor: jobs, panel: panel)
                }
            }
        }
        .font(FolioVisualStyle.TextRole.detail.font)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .padding(.horizontal, 12)
        .padding(.vertical, FolioVisualStyle.Spacing.small)
        .background(theme.bar.style)
    }
}

/// Keep the controls outside the pane gesture that activates a new source.
private struct TargetStatus: View {
    let layout: PaneLayout
    let context: CommandContext

    var body: some View {
        let direction = layout.direction
        let problem = layout.lockedTargetProblem ?? direction.targetProblem
        let locked = layout.lockedTargetID != nil
        let target = layout.targetPane
        let path = direction.targetPath ?? "待选择"
        let name = target?.browser.tabTitle ?? path
        let lockTitle = locked ? "解除目标锁定" : "锁定目标"
        let copy = BrowserCommand.transfer(.copy)
        HStack(spacing: FolioVisualStyle.Spacing.medium) {
            Button {
                if locked {
                    layout.unlockTarget()
                } else if let target {
                    layout.lockTarget(target)
                }
            } label: {
                HStack(spacing: FolioVisualStyle.Spacing.small) {
                    Image(systemName: locked ? "lock.fill" : "lock.open")
                        .foregroundStyle(locked ? Color.accentColor : .secondary)
                    if problem != nil {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    ViewThatFits(in: .horizontal) {
                        Text("目标  \(name)").lineLimit(1).truncationMode(.middle)
                            .frame(minWidth: 72, maxWidth: 148, alignment: .leading)
                        Text("目标").fixedSize()
                        Color.clear.frame(width: 0, height: 1)
                    }
                }
                .contentShape(Rectangle())
            }
            .disabled(!locked && (target == nil || problem != nil))
            .help([lockTitle, path, problem].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityLabel(lockTitle)
            .accessibilityValue(path)
            .accessibilityIdentifier("statusTargetLock")

            Button("交换源和目标", systemImage: "arrow.left.arrow.right", action: layout.swapDirection)
                .labelStyle(.iconOnly)
                .help("交换源和目标")
                .disabled(target == nil)
                .accessibilityIdentifier("statusSwap")

            if context.browser.isLive {
                Button { copy.perform(in: context) } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("复制到目标…", systemImage: "doc.on.doc").fixedSize()
                        Image(systemName: "doc.on.doc")
                    }
                }
                .disabled(target == nil || !copy.isAvailable(in: context))
                .help(problem ?? "复制到 \(path)…")
                .accessibilityLabel("复制到目标…")
                .accessibilityIdentifier("statusCopy")
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
    }
}
