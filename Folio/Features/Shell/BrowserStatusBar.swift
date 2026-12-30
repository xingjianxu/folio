import SwiftUI

struct BrowserSummary {
    let visibleCount: Int
    let hiddenCount: Int
    let showsHiddenItems: Bool
    let selectedItems: [BrowserItem]
    let selectedCount: Int
    private let size: BrowserSizeSummary
    var knownBytes: Int64? { size.knownBytes }
    var unknownCount: Int { size.unknownCount }

    init(browser: BrowserState) {
        let visible = browser.visibleItems
        let selected = browser.selectedItems(in: visible)
        visibleCount = browser.outlineActive ? browser.outlineCount : browser.directory?.window?.total ?? visible.count
        hiddenCount = browser.hiddenCount
        showsHiddenItems = browser.showsHiddenItems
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

    var counts: String {
        if hiddenCount > 0 && !showsHiddenItems {
            return "已选 \(selectedCount) 项，可见 \(visibleCount) 项，已隐藏 \(hiddenCount) 项"
        }
        let base = "已选 \(selectedCount) 项，共 \(visibleCount) 项"
        return hiddenCount > 0 ? base + "，含 \(hiddenCount) 个隐藏项" : base
    }

    var sizeDescription: String { size.sizeDescription }

    var detail: String {
        guard visibleCount > 0 else { return counts }
        let prefix = unknownCount > 0 ? "" : (selectedCount == 0 ? "共计 " : "选中 ")
        return "\(counts) · \(prefix)\(sizeDescription)"
    }
}

struct BrowserStatusBar: View {
    @Environment(\.folioTheme) private var theme
    let context: CommandContext
    let jobs: JobMonitor
    let panel: BottomPanel
    private var browser: BrowserState { context.browser }

    var body: some View {
        let summary = BrowserSummary(browser: browser)
        HStack(spacing: 0) {
            if let archive = browser.archive {
                Text("包内已选 \(archive.selection.count) 项，共 \(archive.entries.count) 项")
                    .lineLimit(1)
                    .accessibilityIdentifier("browserSummary")
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(summary.detail).fixedSize()
                    Text(summary.counts).fixedSize()
                    Text("已选 \(summary.selectedCount) 项")
                }
                .lineLimit(1)
                .accessibilityLabel(summary.detail)
                .accessibilityIdentifier("browserSummary")
                .help(summary.detail)
            }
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
                    let title = panel.tool == .terminal ? "收起终端" : "显示终端"
                    Button(title, systemImage: panel.tool == .terminal ? "terminal.fill" : "terminal") {
                        panel.toggle(in: layout)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(panel.tool == .terminal ? Color.accentColor : .secondary)
                    .disabled(panel.selected == nil && !panel.canStart(in: layout))
                    .help(SettingsStore.shared.active.hint(title, for: .window(.terminal)))
                    .accessibilityIdentifier("toggleTerminal")
                }
                if browser.isLive {
                    ShelfButton(browser: browser)
                    JobStatusButton(monitor: jobs)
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
