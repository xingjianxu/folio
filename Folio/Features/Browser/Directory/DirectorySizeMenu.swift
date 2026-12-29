import SwiftUI

private extension DirectorySizePolicies.Policy {
    var title: String {
        switch self {
        case .default: "自动识别磁盘类型"
        case .automatic: "始终自动计算"
        case .manual: "仅手动计算"
        }
    }
}

struct DirectorySizePolicyMenu: View {
    let source: FolioSourceKey

    var body: some View {
        let policies = DirectorySizePolicies.shared
        Menu {
            Picker("此存储源的树状图和目录预览", selection: Binding(
                get: { policies[source] }, set: { policies[source] = $0 }
            )) {
                ForEach(DirectorySizePolicies.Policy.allCases, id: \.self) { policy in
                    Text(policy.title).tag(policy)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel("目录统计设置")
        .accessibilityValue(policies[source].title)
        .help("设置此存储源的树状图和目录预览如何计算目录大小")
    }
}

struct DirectorySizeMenu: View {
    let browser: BrowserState
    let location: BrowserLocation
    let name: String

    private struct Scan: Equatable {
        let location: BrowserLocation
        let generation: UUID
        let policy: DirectorySizePolicies.Policy
    }

    var body: some View {
        if let source = location.fileLocation?.source, let client = browser.sizeClient {
            let sizes = browser.directorySizes
            let policy = DirectorySizePolicies.shared[source]
            let status = sizes[location]
            let details = status.details
            Menu {
                ForEach(details, id: \.self) { line in Text(line) }
                Divider()
                if status == .measuring {
                    Button("取消计算") { sizes.cancel(location) }
                } else {
                    Button(status.bytes == nil ? "计算目录大小" : "重新计算") {
                        sizes.measure(location, using: client, policy: policy, refresh: true)
                    }
                }
            } label: {
                Text(status.label)
                    .font(.callout)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.vertical, 2)
            .help(details.joined(separator: "\n"))
            .accessibilityIdentifier("directorySize." + name)
            .accessibilityLabel(name + " 的目录大小")
            .accessibilityValue(status.label)
            .task(id: Scan(location: location, generation: sizes.generation, policy: policy)) {
                guard !Task.isCancelled else { return }
                sizes.measure(location, using: client, policy: policy)
            }
        }
    }
}
