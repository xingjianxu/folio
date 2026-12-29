import Foundation
import Observation

/// The directory size policy decides which volumes are safe to scan automatically. Save only
/// explicit source overrides, never paths or results from a particular window.
@MainActor @Observable
final class DirectorySizePolicies {
    typealias Policy = DirectorySizeQuery.Policy
    static let shared = DirectorySizePolicies(defaults: FolioConfiguration.defaults)
    private static let key = "FolioDirectorySizePolicies"
    private let defaults: UserDefaults?
    private var overrides: [String: Int]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        overrides = defaults?.dictionary(forKey: Self.key) as? [String: Int] ?? [:]
    }

    var savedPolicies: [String: Int] { overrides }

    func replacePolicies(with policies: [String: Int]) {
        overrides = policies
        defaults?.set(overrides, forKey: Self.key)
    }

    static func isValid(_ policies: [String: Int]) -> Bool {
        policies.allSatisfy { key, rawValue in
            let parts = key.split(separator: ":", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy {
                guard let data = Data(base64Encoded: String($0)), !data.isEmpty else { return false }
                return String(data: data, encoding: .utf8) != nil
            } && (rawValue == Policy.automatic.rawValue || rawValue == Policy.manual.rawValue)
        }
    }

    private func key(_ source: FolioSourceKey) -> String {
        [source.instanceID, source.sourceID].map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
    }

    subscript(source: FolioSourceKey) -> Policy {
        get {
            switch overrides[key(source)] {
            case Policy.automatic.rawValue: .automatic
            case Policy.manual.rawValue: .manual
            default: .default
            }
        }
        set {
            overrides[key(source)] = newValue == .default ? nil : newValue.rawValue
            defaults?.set(overrides, forKey: Self.key)
        }
    }
}

enum DirectorySizeStatus: Equatable {
    case unmeasured, measuring, cancelled, unreadable(String), measured(FolioDirectorySize)

    var bytes: UInt64? {
        guard case let .measured(size) = self else { return nil }
        return size.logicalBytes
    }

    private func format(_ bytes: UInt64) -> String {
        guard let value = Int64(exactly: bytes) else { return "\(bytes.formatted()) 字节" }
        return value == 0 ? "0 字节" : value.formatted(.byteCount(style: .file))
    }

    var label: String {
        switch self {
        case .unmeasured: "未计算"
        case .measuring: "计算中…"
        case .cancelled: "已取消"
        case .unreadable: "不可读"
        case .measured(let size):
            size.logicalBytes == 0 && size.fileCount == 0 && size.directoryCount == 0
                ? "空目录" : format(size.logicalBytes)
        }
    }

    var details: [String] {
        switch self {
        case .measured(let size):
            return ["逻辑大小 \(format(size.logicalBytes))", "实际占用 \(format(size.allocatedBytes))",
                    "\(size.fileCount) 个文件，\(size.directoryCount) 个子目录"]
        case .unreadable(let message): return [message]
        default: return [label]
        }
    }
}

enum DirectorySizeOrder {
    case name, largest, smallest

    // Keep unknown sizes last in either direction. A stable sort retains the
    // current name order for equal sizes and for unmeasured entries.
    func precedes(_ first: UInt64?, _ second: UInt64?) -> Bool {
        guard self != .name, let first else { return false }
        guard let second else { return true }
        return self == .largest ? first > second : first < second
    }
}

/// The treemap shares one in-flight request per location across its chart and detail rows.
@Observable
final class DirectorySizes {
    private struct Entry {
        let policy: DirectorySizePolicies.Policy
        var status: DirectorySizeStatus
        var task: Task<Void, Never>?
    }

    private var entries: [BrowserLocation: Entry] = [:]
    private(set) var generation = UUID()
    var order = DirectorySizeOrder.name

    subscript(location: BrowserLocation) -> DirectorySizeStatus {
        entries[location]?.status ?? .unmeasured
    }

    deinit {
        for entry in entries.values { entry.task?.cancel() }
    }

    func invalidate() {
        for entry in entries.values { entry.task?.cancel() }
        entries.removeAll()
        generation = UUID()
    }

    func cancel(_ location: BrowserLocation) {
        guard let task = entries[location]?.task else { return }
        task.cancel()
        entries[location]?.task = nil
        entries[location]?.status = .cancelled
    }

    @MainActor @discardableResult
    func measure(_ location: BrowserLocation, using client: any DirectorySizeClient,
                 policy: DirectorySizePolicies.Policy, refresh: Bool = false) -> Task<Void, Never>? {
        guard let target = location.fileLocation, target.address.local.kind == .directory else { return nil }
        if !refresh, let entry = entries[location], entry.policy == policy { return entry.task }
        cancel(location)
        guard refresh || policy != .manual else {
            entries[location] = Entry(policy: policy, status: .unmeasured)
            return nil
        }

        var request = DirectorySizeQuery()
        request.location = target
        request.policy = policy
        request.refresh = refresh
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let status: DirectorySizeStatus
            do {
                let size = try await client.measureDirectory(request)
                status = size.map(DirectorySizeStatus.measured) ?? .unmeasured
            } catch {
                status = .unreadable(error.localizedDescription)
            }
            // Cancellation can race a late reply after a refresh or navigation.
            guard !Task.isCancelled else { return }
            self?.entries[location] = Entry(policy: policy, status: status)
        }
        entries[location] = Entry(policy: policy, status: .measuring, task: task)
        return task
    }

    func logicalBytes(for item: BrowserItem) -> Int64? {
        if let folder = item.destination { return self[folder].bytes.flatMap(Int64.init(exactly:)) }
        return item.byteCount
    }

    func sorted(_ items: [BrowserItem]) -> [BrowserItem] {
        guard order != .name else { return items }
        func size(_ item: BrowserItem) -> UInt64? {
            guard item.kind == .file else { return nil }
            return item.byteCount.flatMap(UInt64.init(exactly:))
        }
        return items.sorted { order.precedes(size($0), size($1)) }
    }
}

/// The status bar can summarize a selection or a whole result, while the
/// treemap only summarizes its displayed page. Missing rows remain unknown.
struct BrowserSizeSummary {
    let knownBytes: Int64?
    let unknownCount: Int

    init(items: [BrowserItem], sizes: DirectorySizes, flat: Bool = false, count: Int? = nil) {
        var sum: Int64 = 0
        var knownCount = 0
        for item in items {
            guard let bytes = flat ? item.byteCount : sizes.logicalBytes(for: item), bytes >= 0 else { continue }
            let (next, overflow) = sum.addingReportingOverflow(bytes)
            guard !overflow else { continue }
            sum = next
            knownCount += 1
        }
        knownBytes = knownCount == 0 ? nil : sum
        unknownCount = (count ?? items.count) - knownCount
    }

    var sizeDescription: String {
        guard let knownBytes else { return "大小未知" }
        let size = knownBytes.formatted(.byteCount(style: .file))
        return unknownCount == 0 ? size : "已知 \(size)，另有 \(unknownCount) 项大小未知"
    }
}
