import SwiftUI

struct DirectorySizeOptions: View {
    let browser: BrowserState
    let source: FolioSourceKey

    var body: some View {
        @Bindable var sizes = browser.directorySizes
        if browser.directory?.window == nil {
            Picker("按文件大小排序", selection: $sizes.order) {
                Text("名称顺序").tag(DirectorySizeOrder.name)
                Text("从大到小").tag(DirectorySizeOrder.largest)
                Text("从小到大").tag(DirectorySizeOrder.smallest)
            }
            .pickerStyle(.inline)
        } else {
            Text("分页列表按名称排列")
        }
        Divider()
        let policies = DirectorySizePolicies.shared
        Picker("此存储源的树状图和目录预览", selection: Binding(
            get: { policies[source] }, set: { policies[source] = $0 }
        )) {
            Text("自动识别磁盘类型").tag(DirectorySizePolicies.Policy.default)
            Text("始终自动计算").tag(DirectorySizePolicies.Policy.automatic)
            Text("仅手动计算").tag(DirectorySizePolicies.Policy.manual)
        }
        .pickerStyle(.inline)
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
