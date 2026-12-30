import Foundation
import NetFS
import Observation

@MainActor @Observable
final class SMBDiscovery: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    struct Server: Identifiable {
        let name: String
        let host: String
        let port: Int
        var id: String { name }
    }
    private(set) var servers = [Server]()
    private(set) var failure: String?
    private let browser = NetServiceBrowser()
    private var pending = [String: NetService]()

    func start() {
        browser.delegate = self
        browser.searchForServices(ofType: "_smb._tcp.", inDomain: "local.")
    }
    func stop() {
        browser.stop()
        pending.values.forEach { $0.stop() }
        pending.removeAll()
        servers.removeAll()
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        failure = "无法发现设备。请检查本地网络权限，或手动填写主机。"
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        pending[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 8)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        pending.removeValue(forKey: service.name)?.stop()
        servers.removeAll { $0.name == service.name }
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard pending[sender.name] === sender, let host = sender.hostName, sender.port > 0 else { return }
        servers.removeAll { $0.name == sender.name }
        servers.append(Server(name: sender.name, host: host, port: sender.port))
    }
}

/// NetFS owns the system authentication and share-selection UI. Cancellation suppresses its callback.
@MainActor
final class SMBMount {
    private var request: AsyncRequestID?
    private var pending: CheckedContinuation<[String], Error>?

    func connect(_ spec: NetworkConnection, password: String?) async throws -> [String] {
        guard let url = spec.smbURL else { throw MountFailure("SMB 地址无效。") }
        let open = NSMutableDictionary(dictionary: [kNAUIOptionKey: kNAUIOptionAllowUI])
        if spec.guest { open[kNetFSUseGuestKey] = true }
        let mount = NSMutableDictionary()
        if spec.readOnly { mount[kNetFSMountFlagsKey] = MNT_RDONLY }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                let status = NetFSMountURLAsync(url as CFURL, nil, spec.user.isEmpty ? nil : spec.user as CFString,
                                                password as CFString?, open, mount, &request, .main) {
                    [self] code, _, paths in
                    let values = (paths as? [String]) ?? []
                    Task { @MainActor in finish(code, paths: values) }
                }
                if status != 0 { finish(status, paths: []) }
            }
        } onCancel: {
            Task { @MainActor in
                if let request = self.request, NetFSMountURLCancel(request) == 0 { self.finish(-128, paths: []) }
            }
        }
    }

    private func finish(_ status: Int32, paths: [String]) {
        defer { pending = nil; request = nil }
        if status == -128 || status == ECANCELED { pending?.resume(throwing: CancellationError()) }
        else if status == 0 && !paths.isEmpty { pending?.resume(returning: paths) }
        else { pending?.resume(throwing: MountFailure("SMB 连接失败（\(status)）。请检查共享名称、权限和登录信息。")) }
    }
}
