import SwiftUI

struct QueueControls: View {
    let queue: JobQueue
    var docked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let snapshot = queue.snapshot {
                if !docked { QueueButtons(queue: queue, snapshot: snapshot) }
                if snapshot.manual {
                    Text("新任务等待启动，可单独立即执行。").foregroundStyle(.secondary)
                }
                if snapshot.globalLimit > 0 {
                    Text("全局限速 \(snapshot.globalLimit.jobSize)/s").foregroundStyle(.secondary)
                }
            }
            if queue.snapshot == nil, queue.readError == nil {
                Text("正在读取队列…").foregroundStyle(.secondary).frame(height: 18)
            }
            if let message = queue.editError ?? queue.readError {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    if queue.editError != nil {
                        Button("关闭", systemImage: "xmark") { queue.editError = nil }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.footnote)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, docked ? 0 : 6)
    }
}

struct QueueButtons: View {
    let queue: JobQueue
    let snapshot: FolioQueueSnapshot
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Button("自动调度") { Task { await queue.change(.parallelism(0)) } }
                Button("串行") { Task { await queue.change(.parallelism(1)) } }
                Menu("并行数") {
                    ForEach(2...32, id: \.self) { number in
                        Button("\(number) 项") {
                            Task { await queue.change(.parallelism(UInt32(number))) }
                        }
                    }
                }
                Divider()
                LimitMenu(title: "全局限速", limit: snapshot.globalLimit) { limit in
                    Task { await queue.change(.globalLimit(limit)) }
                }
            } label: {
                if compact {
                    Image(systemName: "slider.horizontal.3").accessibilityLabel(policy(snapshot.parallelism))
                } else {
                    Label(policy(snapshot.parallelism), systemImage: "slider.horizontal.3")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("设置任务队列的并行数和全局限速")
            .accessibilityIdentifier("queueSettings")
            if !compact { Spacer(minLength: 0) }
            Button {
                Task { await queue.change(.manual(!snapshot.manual)) }
            } label: {
                let title = snapshot.manual ? "启动队列" : "手动排队"
                if compact {
                    Label(title, systemImage: snapshot.manual ? "play.fill" : "pause.rectangle")
                        .labelStyle(.iconOnly)
                } else {
                    Text(title)
                }
            }
            .help(snapshot.manual ? "按顺序放行全部排队任务" : "新任务先排队，已开始的任务继续执行")
            .accessibilityIdentifier("queueManual")
        }
        .disabled(queue.editing || queue.readError != nil)
    }

    private func policy(_ value: UInt32) -> String {
        switch value {
        case 0: "自动调度"
        case 1: "串行"
        default: "并行 \(value) 项"
        }
    }
}

private struct LimitMenu: View {
    let title: String
    let limit: UInt64
    let change: @MainActor @Sendable (UInt64) -> Void

    var body: some View {
        Menu(title) {
            Picker(title, selection: Binding(get: { limit }, set: change)) {
                Text("不限速").tag(UInt64(0))
                ForEach([UInt64(64_000), 256_000, 1_000_000, 5_000_000, 10_000_000, 50_000_000, 100_000_000],
                        id: \.self) { value in
                    Text("\(value.jobSize)/s").tag(value)
                }
            }
            .labelsHidden()
            .pickerStyle(.inline)
        }
    }
}

struct JobScheduling: View {
    let queue: JobQueue
    let row: FolioQueueEntry
    let paused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Menu {
                    Button("立即执行") { change(.priority(.immediate)) }
                    Divider()
                    Button("上移") { if let previous { change(.swap(previous)) } }
                        .disabled(previous == nil)
                    Button("下移") { if let next { change(.swap(next)) } }
                        .disabled(next == nil)
                    Divider()
                    ForEach([FolioQueuePriority.high, .normal, .background], id: \.self) { level in
                        Button(level.title) { change(.priority(level)) }
                    }
                    Divider()
                    LimitMenu(title: "任务限速", limit: row.jobLimit) { change(.jobLimit($0)) }
                } label: {
                    Text(row.priority.title)
                }
                .fixedSize()
                .menuStyle(.borderlessButton)
                .accessibilityIdentifier("queueJob.\(row.jobID)")
                .help("调整同级排队顺序、优先级和任务限速")
                .disabled(queue.editing || queue.readError != nil)
                if !paused {
                    Text(row.phaseTitle)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("queuePhase.\(row.jobID)")
                }
            }
            if row.jobLimit > 0 {
                Text("任务限速 \(row.jobLimit.jobSize)/s").foregroundStyle(.secondary)
            }
            if !paused, row.phase == .executing, let values = queue.rates[row.jobID]?.values,
               let speed = values.last, row.bytesDone > 0 {
                HStack {
                    Text("\(UInt64(min(speed, Double(Int64.max))).jobSize)/s")
                        .monospacedDigit()
                        .accessibilityIdentifier("queueRate.\(row.jobID)")
                    if row.hasRemainingSeconds {
                        Text("约剩 \(Duration.seconds(Double(row.remainingSeconds)).formatted(.time(pattern: .hourMinuteSecond)))")
                            .foregroundStyle(.secondary)
                    }
                }
                if values.count > 1 {
                    RateCurve(values: values)
                        .stroke(Color.accentColor, lineWidth: 1.5)
                        .frame(height: 26)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("传输速率曲线")
                        .accessibilityIdentifier("queueCurve.\(row.jobID)")
                        .help("最近 \(values.count) 次采样，按实际执行时间计算")
                }
            }
            if row.hasRemainingBytes && row.remainingBytes > 0 {
                let available = row.hasAvailableBytes ? " · 可用约 \(row.availableBytes.jobSize)" : ""
                Text("还需约 \(row.remainingBytes.jobSize)\(available)")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .controlSize(.small)
    }

    private var neighbors: [String] {
        (queue.snapshot?.entries ?? []).filter {
            $0.priority == row.priority && [.manual, .capacity, .network, .device].contains($0.phase)
        }.map(\.jobID)
    }

    private var previous: String? { neighbor(-1) }
    private var next: String? { neighbor(1) }

    private func neighbor(_ offset: Int) -> String? {
        let ids = neighbors
        guard let index = ids.firstIndex(of: row.jobID),
              ids.indices.contains(index + offset) else { return nil }
        return ids[index + offset]
    }

    private func change(_ edit: FolioQueueChange.Edit) {
        Task { await queue.change(edit, jobID: row.jobID) }
    }
}

private extension FolioQueuePriority {
    var title: String {
        switch self {
        case .background: "后台"
        case .high: "高优先级"
        case .immediate: "立即执行"
        default: "普通"
        }
    }
}

private extension FolioQueueEntry {
    var phaseTitle: String {
        switch phase {
        case .manual: "等待启动"
        case .executing: "执行中"
        case .capacity: "等待并行名额"
        case .device: "等待设备空闲"
        case .network: "等待网络空闲"
        case .locked: "等待文件锁"
        default: "准备中"
        }
    }
}

private struct RateCurve: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        let peak = max(1, values.max() ?? 0)
        return Path { path in
            for (index, value) in values.enumerated() {
                let point = CGPoint(x: rect.minX + rect.width * Double(index) / Double(values.count - 1),
                                    y: rect.maxY - 2 - (rect.height - 4) * value / peak)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }
}
