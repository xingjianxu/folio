import dnssd
import Foundation
import NetFS
import Network
import Observation

enum SMBBrowseEvent: Sendable {
    case resolved(SMBDiscovery.Server)
    case removed(String)
    case failed
}

@MainActor
protocol SMBBrowseBackend: AnyObject {
    func start(onEvent: @escaping @MainActor (SMBBrowseEvent) -> Void)
    func stop()
}

/// Modern `NWBrowser` + non-blocking `DNSServiceResolve` backend replacing deprecated
/// `NetServiceBrowser` / `NetService`.
@MainActor
final class NWSMBBrowseBackend: SMBBrowseBackend {
    private final class Core: @unchecked Sendable {
        private final class ResolverEntry {
            let name: String
            let core: Core
            var serviceRef: DNSServiceRef?
            var timeout: DispatchWorkItem?

            init(name: String, core: Core) {
                self.name = name
                self.core = core
            }
        }

        private let queue = DispatchQueue(label: "cn.bixlab.Folio.smbDiscovery", qos: .userInitiated)
        private var browser: NWBrowser?
        private var activeServices = Set<String>()
        private var resolvers: [String: ResolverEntry] = [:]
        private var emit: (@MainActor (SMBBrowseEvent) -> Void)?

        func start(onEvent: @escaping @MainActor (SMBBrowseEvent) -> Void) {
            queue.async { [self] in
                stopLocked()
                emit = onEvent
                let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: "local."), using: .tcp)
                browser.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .failed, .waiting:
                        self.send(.failed)
                    default:
                        break
                    }
                }
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    self?.handleResults(results)
                }
                self.browser = browser
                browser.start(queue: queue)
            }
        }

        func stop() {
            queue.async { [self] in
                stopLocked()
            }
        }

        deinit {
            let pendingBrowser = browser
            let pendingResolvers = resolvers
            browser = nil
            resolvers.removeAll()
            pendingBrowser?.cancel()
            for entry in pendingResolvers.values {
                entry.timeout?.cancel()
                if let ref = entry.serviceRef {
                    DNSServiceRefDeallocate(ref)
                }
            }
        }

        private func stopLocked() {
            emit = nil
            browser?.stateUpdateHandler = nil
            browser?.browseResultsChangedHandler = nil
            browser?.cancel()
            browser = nil
            activeServices.removeAll()
            for name in Array(resolvers.keys) {
                cancelResolverLocked(name: name)
            }
        }

        private func send(_ event: SMBBrowseEvent) {
            guard let emit else { return }
            Task { @MainActor in
                emit(event)
            }
        }

        private func handleResults(_ results: Set<NWBrowser.Result>) {
            var found: [String: (type: String, domain: String, interfaceIndex: UInt32)] = [:]
            for result in results {
                if case let .service(name, type, domain, interface) = result.endpoint {
                    found[name] = (type, domain, UInt32(interface?.index ?? 0))
                }
            }
            let nextNames = Set(found.keys)
            for removed in activeServices.subtracting(nextNames) {
                cancelResolverLocked(name: removed)
                send(.removed(removed))
            }
            for added in nextNames.subtracting(activeServices) {
                guard let info = found[added] else { continue }
                resolveLocked(name: added, type: info.type, domain: info.domain, interfaceIndex: info.interfaceIndex)
            }
            activeServices = nextNames
        }

        private func resolveLocked(name: String, type: String, domain: String, interfaceIndex: UInt32) {
            cancelResolverLocked(name: name)
            let entry = ResolverEntry(name: name, core: self)
            let context = Unmanaged.passUnretained(entry).toOpaque()
            var ref: DNSServiceRef?
            let status = DNSServiceResolve(
                &ref,
                0,
                interfaceIndex,
                name,
                type,
                domain,
                { _, _, _, errorCode, _, hostTarget, portBE, _, _, rawContext in
                    guard let rawContext else { return }
                    let entry = Unmanaged<ResolverEntry>.fromOpaque(rawContext).takeUnretainedValue()
                    let core = entry.core
                    guard core.resolvers[entry.name] === entry else { return }
                    guard errorCode == kDNSServiceErr_NoError, let hostTarget else {
                        core.cancelResolverLocked(name: entry.name)
                        return
                    }
                    let host = String(cString: hostTarget)
                    let port = Int(UInt16(bigEndian: portBE))
                    core.cancelResolverLocked(name: entry.name)
                    guard port > 0 else { return }
                    core.send(.resolved(SMBDiscovery.Server(name: entry.name, host: host, port: port)))
                },
                context
            )
            guard status == kDNSServiceErr_NoError, let ref else { return }
            entry.serviceRef = ref
            let queueStatus = DNSServiceSetDispatchQueue(ref, queue)
            guard queueStatus == kDNSServiceErr_NoError else {
                DNSServiceRefDeallocate(ref)
                return
            }
            let timeout = DispatchWorkItem { [weak self] in
                self?.cancelResolverLocked(name: name)
            }
            entry.timeout = timeout
            resolvers[name] = entry
            queue.asyncAfter(deadline: .now() + 8, execute: timeout)
        }

        private func cancelResolverLocked(name: String) {
            guard let entry = resolvers.removeValue(forKey: name) else { return }
            entry.timeout?.cancel()
            entry.timeout = nil
            if let ref = entry.serviceRef {
                entry.serviceRef = nil
                DNSServiceRefDeallocate(ref)
            }
        }
    }

    private let core = Core()

    func start(onEvent: @escaping @MainActor (SMBBrowseEvent) -> Void) {
        core.start(onEvent: onEvent)
    }

    func stop() {
        core.stop()
    }
}

@MainActor @Observable
final class SMBDiscovery {
    struct Server: Identifiable, Equatable, Sendable {
        let name: String
        let host: String
        let port: Int
        var id: String { name }
    }

    private(set) var servers = [Server]()
    private(set) var failure: String?
    private let backend: SMBBrowseBackend
    private var running = false

    init(backend: SMBBrowseBackend = NWSMBBrowseBackend()) {
        self.backend = backend
    }

    func start() {
        failure = nil
        running = true
        backend.start { [weak self] event in
            guard let self, self.running else { return }
            switch event {
            case .failed:
                self.failure = "无法发现设备。请检查本地网络权限，或手动填写主机。"
            case .removed(let name):
                self.servers.removeAll { $0.name == name }
            case .resolved(let server):
                self.servers.removeAll { $0.name == server.name }
                self.servers.append(server)
            }
        }
    }

    func stop() {
        running = false
        backend.stop()
        servers.removeAll()
        failure = nil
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
