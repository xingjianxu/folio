import SwiftUI

struct PaneRoleView: View {
    let layout: PaneLayout
    let pane: PaneState
    @State private var showsPreview = false
    @State private var createsGroup = false
    @State private var transfer: PaneTransfer?

    var body: some View {
        let direction = layout.direction
        let target = direction.targetPath ?? "待选择"
        let locked = layout.lockedTargetID != nil
        let targetDescription = target + (direction.isTargetReadOnly ? "（只读）" : "")
            + (locked ? "（已锁定）" : "")

        if layout.activePane === pane {
            Menu {
                Text("源  \(direction.sourcePath)")
                Text("目标  \(targetDescription)")
                if let problem = layout.lockedTargetProblem { Text(problem) }
                lockCommands
                Divider()
                Button("交换源和目标", action: layout.swapDirection)
                    .disabled(layout.targetPane == nil)
                if pane.browser.isLive {
                    if pane.browser.archive == nil {
                        transferCommands
                        ArchiveCommands(browser: pane.browser, layout: layout)
                    }
                } else {
                    Button("预演复制到目标") { showsPreview = true }
                        .disabled(!direction.canPreviewCopy)
                }
                Divider()
                // Keep the split actions above variable-length link and tool
                // lists, especially when the menu opens in a lower pane.
                Button("向右拆分面板") { layout.split(pane, along: .horizontal) }
                Button("向下拆分面板") { layout.split(pane, along: .vertical) }
                Divider()
                if pane.browser.isLive {
                    Button("新建联动组…") { createsGroup = true }
                        .disabled(!layout.canLink(pane))
                    ForEach(layout.linkGroups) { group in
                        Button("加入「\(group.name)」 · \(group.tint.rawValue)") {
                            layout.setLinkGroup(group, for: pane)
                        }
                        .disabled(pane.link.group === group || !layout.canLink(pane))
                    }
                    if pane.link.group != nil {
                        Button("退出联动组") { layout.setLinkGroup(nil, for: pane) }
                    }
                    Divider()
                }
                Button("新建预览面板") {
                    layout.openTool(.preview(nil))
                }
                .disabled(PanePreview(selectionIn: pane.browser) == nil)
                Button("新建检查器面板") { layout.openTool(.inspector(nil)) }
                if pane.browser.isLive { Button("新建暂存面板") { layout.openTool(.shelf) } }
                Button("新建任务面板") { layout.openTool(.jobs(nil)) }
                #if os(macOS)
                if pane.browser.isLive { TerminalCommands(layout: layout, pane: pane) }
                if !layout.floatingTools.isEmpty {
                    Button("停靠所有浮动面板") {
                        for tool in layout.floatingTools { layout.setFloating(false, for: tool) }
                    }
                }
                #endif
                Divider()
                if layout.isSplit {
                    Button(layout.isMaximized ? "还原面板布局" : "最大化当前面板", action: layout.toggleMaximized)
                    Button("与目标面板交换位置", action: layout.swapPositions)
                        .disabled(layout.targetPane == nil)
                }
                if layout.panes.count > 2 {
                    Menu("切换面板") {
                        ForEach(layout.panes) { other in
                            Button("\(layout.position(of: other))  \(other.browser.tabTitle ?? "位置不可用")") {
                                layout.activate(other)
                            }
                            .disabled(other === pane)
                        }
                    }
                }
                Button("关闭当前面板") { layout.close(pane) }
                    .disabled(layout.panes.count == 1)
            } label: {
                if layout.lockedTargetProblem != nil {
                    Label("源", systemImage: "exclamationmark.triangle.fill")
                } else if layout.panes.count > 1 {
                    Text("源")
                } else {
                    Image(systemName: "folder.fill")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("查看源和目标、调整面板布局")
            .accessibilityLabel("源面板")
            .accessibilityValue(direction.sourcePath)
            .accessibilityIdentifier("paneDirection")
            .sheet(isPresented: $createsGroup) { NewLinkGroup(layout: layout, pane: pane) }
            .sheet(item: $transfer) { TransferSheet(transfer: $0) }
            .alert("复制方向预演", isPresented: $showsPreview) {
                Button("好") {}
            } message: {
                Text("从 \(direction.sourcePath) 到 \(target)\n仅展示方向，不会写入文件。")
            }
        } else if layout.targetPane === pane {
            Text(locked ? "目标 \(Image(systemName: "lock.fill"))" : "目标")
                .foregroundStyle(locked ? Color.accentColor : .secondary)
                .fixedSize()
                .help([targetDescription, direction.targetProblem].compactMap { $0 }.joined(separator: "\n"))
                .accessibilityLabel("目标面板")
                .accessibilityValue(targetDescription)
                .accessibilityIdentifier("paneTarget")
        } else {
            Text("浏览")
                .foregroundStyle(.secondary)
                .fixedSize()
                .help(layout.position(of: pane))
                .accessibilityLabel(layout.position(of: pane))
        }
    }

    @ViewBuilder private var lockCommands: some View {
        if layout.lockedTargetID != nil {
            Button("解除目标锁定", action: layout.unlockTarget)
        } else if let target = layout.targetPane {
            Button("锁定目标") { layout.lockTarget(target) }
                .disabled(layout.direction.targetProblem != nil)
        }
        if layout.panes.count > 2 || (layout.panes.count == 2 && layout.targetPane == nil) {
            Menu("选择并锁定目标") {
                ForEach(layout.panes.filter { $0 !== pane }) { other in
                    let candidate = PaneDirection(source: pane.browser, target: other.browser)
                    let path = candidate.targetPath ?? "位置不可用"
                    Button("\(layout.position(of: other))  \(path)") { layout.lockTarget(other) }
                        .disabled(candidate.targetProblem != nil || layout.lockedTargetID == other.id)
                }
            }
        }
    }

    @ViewBuilder private var transferCommands: some View {
        let source = pane.browser
        let target = layout.targetPane?.browser
        let copyProblem = PaneTransfer.problem(.copy, source: source, target: target, layout: layout)
        let linkProblem = PaneTransfer.problem(.createSymlink, source: source, target: target, layout: layout)
        let moveProblem = PaneTransfer.problem(.move, source: source, target: target, layout: layout)
        Divider()
        Button(TransferKind.copy.actionTitle(in: layout) + "…") {
            transfer = PaneTransfer(.copy, source: source, target: target, layout: layout)
        }
        .disabled(copyProblem != nil)
        Button(TransferKind.move.actionTitle(in: layout) + "…") {
            transfer = PaneTransfer(.move, source: source, target: target, layout: layout)
        }
        .disabled(moveProblem != nil)
        Button(TransferKind.createSymlink.actionTitle(in: layout) + "…") {
            transfer = PaneTransfer(.createSymlink, source: source, target: target, layout: layout)
        }
        .disabled(linkProblem != nil)
        if let message = copyProblem ?? linkProblem ?? moveProblem, message != layout.lockedTargetProblem { Text(message) }
    }
}
