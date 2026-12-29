import SwiftUI

struct IndexResourceSettings: View {
    let policy: FolioIndexSettingsPolicy
    let save: (FolioIndexSettingsPolicy) -> Void
    @State private var draft: Draft

    init(policy: FolioIndexSettingsPolicy, save: @escaping (FolioIndexSettingsPolicy) -> Void) {
        self.policy = policy
        self.save = save
        _draft = State(initialValue: Draft(policy))
    }

    var body: some View {
        Section("调度与资源限制") {
            Toggle("仅接通电源时扫描", isOn: $draft.externalPowerOnly)
            Toggle("等待设备空闲", isOn: $draft.requiresIdle)
            if draft.requiresIdle {
                TextField("最少空闲秒数", value: $draft.idleSeconds, format: .number)
            }
            TextField("CPU 时间份额（%）", value: $draft.cpuPercent, format: .number)
            Stepper("写入线程：\(draft.writerThreads)", value: $draft.writerThreads, in: 1...4)
            TextField("写入内存上限（MB）", value: $draft.writerMemoryMB, format: .number)
            Toggle("限制索引磁盘占用", isOn: $draft.limitsDisk)
            if draft.limitsDisk {
                TextField("磁盘占用上限（MB）", value: $draft.diskMB, format: .number)
            }
            if !draft.isValid {
                Text("CPU 份额须为 1%–100%。每个写入线程至少需要 15 MB，写入内存总量不超过 512 MB。启用的空闲时长和磁盘上限须大于零。")
                    .foregroundStyle(.secondary)
            }
            Button("应用资源设置") {
                save(draft.applying(to: policy))
            }
            .disabled(draft == Draft(policy) || !draft.isValid)
        }
        .onChange(of: policy) { _, latest in draft = Draft(latest) }
    }

    private struct Draft: Equatable {
        static let bytesPerMB: UInt64 = 1_000_000

        var externalPowerOnly: Bool
        var requiresIdle: Bool
        var idleSeconds: Int
        var cpuPercent: Int
        var writerThreads: Int
        var writerMemoryMB: Int
        var limitsDisk: Bool
        var diskMB: Int

        init(_ policy: FolioIndexSettingsPolicy) {
            externalPowerOnly = policy.externalPowerOnly
            requiresIdle = policy.hasIdleSeconds
            idleSeconds = policy.hasIdleSeconds ? Int(clamping: policy.idleSeconds) : 60
            cpuPercent = Int(policy.cpuPercent)
            writerThreads = Int(policy.writerThreads)
            writerMemoryMB = Int(policy.writerMemoryBytes / Self.bytesPerMB)
            limitsDisk = policy.hasDiskBytes
            diskMB = policy.hasDiskBytes ? max(1, Int(policy.diskBytes / Self.bytesPerMB)) : 1024
        }

        var isValid: Bool {
            (1...100).contains(cpuPercent)
                && (1...4).contains(writerThreads)
                && (15 * writerThreads...512).contains(writerMemoryMB)
                && (!requiresIdle || idleSeconds > 0)
                && (!limitsDisk || (1...Int(UInt64.max / Self.bytesPerMB)).contains(diskMB))
        }

        func applying(to policy: FolioIndexSettingsPolicy) -> FolioIndexSettingsPolicy {
            var update = policy
            let original = Draft(policy)
            update.externalPowerOnly = externalPowerOnly
            update.cpuPercent = UInt32(cpuPercent)
            update.writerThreads = UInt32(writerThreads)
            if writerMemoryMB != original.writerMemoryMB {
                update.writerMemoryBytes = UInt64(writerMemoryMB) * Self.bytesPerMB
            }
            if requiresIdle {
                update.idleSeconds = UInt64(idleSeconds)
            } else {
                update.clearIdleSeconds()
            }
            if !limitsDisk {
                update.clearDiskBytes()
            } else if !original.limitsDisk || diskMB != original.diskMB {
                update.diskBytes = UInt64(diskMB) * Self.bytesPerMB
            }
            return update
        }
    }
}
