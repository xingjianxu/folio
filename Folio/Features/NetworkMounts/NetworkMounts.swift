import AppKit
import Observation

@MainActor protocol NetworkMountProvider {
    func mount(_ connection: NetworkConnection, password: String?) async throws -> [String]
    func unmount(_ volume: VolumeReceipt) async throws
}

struct SystemMountProvider: NetworkMountProvider {
    func mount(_ connection: NetworkConnection, password: String?) async throws -> [String] {
        switch connection.kind {
        case .smb: try await SMBMount().connect(connection, password: password)
        case .sftp, .ftp: try await MountTools().connect(connection, password: password)
        }
    }

    func unmount(_ volume: VolumeReceipt) async throws {
        guard VolumeReceipt.current()[volume.path] == volume else { throw MountFailure.offline }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            FileManager.default.unmountVolume(at: volume.url, options: [.withoutUI]) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }
}

@MainActor @Observable
final class NetworkMounts {
    private let settings: SettingsStore
    private let provider: any NetworkMountProvider
    private let volumes: () -> [String: VolumeReceipt]
    private var catalog: NetworkCatalog
    private var mounted = [UUID: VolumeReceipt]()
    private var unsaved = [UUID: VolumeReceipt]()
    private var tasks = [UUID: Task<Void, Never>]()
    private var saving = Set<UUID>()
    private(set) var disconnecting = Set<UUID>()
    private(set) var messages = [UUID: String]()
    private(set) var queues = [UUID: FTPControl.Queue]()
    private(set) var tools = MountTools()
    var showSettings = false
    var addRequested = false
    private let route: (UUID) -> Void
    var unreadable: Bool { catalog.unreadable }
    var canTerminate: Bool {
        tasks.isEmpty && saving.isEmpty && unsaved.keys.allSatisfy { mounted[$0] == nil }
    }

    init(directory: URL, settings: SettingsStore, provider: any NetworkMountProvider = SystemMountProvider(),
         volumes: @escaping () -> [String: VolumeReceipt] = VolumeReceipt.current,
         route: @escaping (UUID) -> Void = { MainWindowPolicy.shared.route(.networkVolume($0)) }) {
        self.route = route
        self.settings = settings
        self.provider = provider
        self.volumes = volumes
        catalog = NetworkCatalog(directory: directory)
        refresh()
    }

    var connections: [NetworkConnection] {
        catalog.records.map(\.connection).filter { $0.profile == settings.active.id }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func refresh() {
        let current = volumes()
        var live = [UUID: VolumeReceipt]()
        var entries = [String: NetworkVolumes.Entry]()
        for record in catalog.records {
            guard let volume = unsaved[record.id] ?? record.receipt else { continue }
            // Guard a reused SMB path even on a cold start. A live receipt takes precedence
            // over an older connection in another profile that used the same mount point.
            let matches = current[volume.path] == volume
            if matches { live[record.id] = volume }
            if matches || entries[volume.path] == nil {
                entries[volume.path] = .init(connection: record.connection, volume: volume)
            }
        }
        for entry in entries.values { NetworkVolumes.register(entry) }
        if mounted != live { mounted = live }
        let detected = MountTools()
        if detected != tools { tools = detected }
    }

    func busy(_ id: UUID) -> Bool { tasks[id] != nil || saving.contains(id) }
    func volume(_ id: UUID) -> VolumeReceipt? { mounted[id] }
    func listed(_ path: String) -> Bool { connections.contains { mounted[$0.id]?.path == path } }

    private func checkEditable(_ spec: NetworkConnection) throws {
        refresh()
        guard settings.active.id == spec.profile, !busy(spec.id), mounted[spec.id] == nil else { throw MountFailure.busy }
        if let old = catalog.records.first(where: { $0.id == spec.id })?.connection {
            guard old.profile == spec.profile else { throw MountFailure.offline }
            if old.kind == .ftp && FileManager.default.fileExists(atPath: FTPControl(old).directory) {
                throw MountFailure.pending
            }
        }
    }

    @discardableResult
    func save(_ draft: NetworkConnection, password: String?) async throws -> NetworkConnection {
        var spec = try draft.validated()
        try checkEditable(spec)
        guard !connections.contains(where: { $0.id != spec.id && $0.name == spec.name }) else {
            throw MountFailure("当前配置方案中已有同名连接。")
        }
        try settings.persistProfile()
        let old = connections.first { $0.id == spec.id }
        saving.insert(spec.id)
        defer { saving.remove(spec.id) }
        if let old, !old.sameAccount(as: spec) {
            // Clear first. An interrupted edit must never send an old password to a new server.
            if old.usesPassword { try await ProfileCredentials.shared.remove(old.account) }
        }
        if let old, !old.sameAccount(as: spec) || old.directory != spec.directory {
            spec.session = UUID()
        }
        guard settings.active.id == spec.profile else { throw MountFailure.offline }
        try catalog.update(spec.id, to: .init(connection: spec))
        messages[spec.id] = nil
        if spec.usesPassword, let password, !password.isEmpty {
            try await ProfileCredentials.shared.save(Data(password.utf8), for: spec.account)
        }
        return spec
    }

    func remove(_ spec: NetworkConnection, passwordOnly: Bool = false) async throws {
        try checkEditable(spec)
        guard connections.contains(spec) else { throw MountFailure.offline }
        saving.insert(spec.id)
        defer { saving.remove(spec.id) }
        if spec.usesPassword { try await ProfileCredentials.shared.remove(spec.account) }
        if !passwordOnly { try catalog.update(spec.id, to: nil) }
        messages[spec.id] = nil
    }

    /// Settings can outlive every browser window. Route only the connection ID,
    /// then recheck its profile and mounted volume in the receiving window.
    func open(_ id: UUID, in browser: BrowserState? = nil) {
        refresh()
        guard connections.contains(where: { $0.id == id }), let volume = mounted[id] else { return }
        guard let browser else {
            route(id)
            return
        }
        let root = browser.initialLocation ?? BrowserLocation(FolioContext.shared.initialLocation)
        if let destination = root.replacingPath(LocalFiles.path(of: volume.url)) {
            browser.navigate(to: destination)
        }
    }

    func connect(_ spec: NetworkConnection, in target: BrowserState? = nil) {
        refresh()
        guard !busy(spec.id), connections.contains(spec) else { return }
        if mounted[spec.id] != nil { open(spec.id, in: target); return }
        messages[spec.id] = nil
        let fromSettings = target == nil
        tasks[spec.id] = Task { [weak target] in
            defer { tasks[spec.id] = nil }
            do {
                if spec.kind != .smb && provider is SystemMountProvider {
                    _ = try tools.executable(for: spec.kind)
                }
                let password = try await credentials(spec)
                try Task.checkCancellation()
                guard connections.contains(spec) else { throw CancellationError() }
                let paths = try await provider.mount(spec, password: password)
                let current = volumes()
                guard let path = paths.first, let volume = current[path], volume.valid,
                      spec.kind == .smb || path == spec.mountPath else { throw MountFailure.offline }
                let record = NetworkCatalog.Record(connection: spec, receipt: volume)
                do {
                    try catalog.update(spec.id, to: record)
                    unsaved[spec.id] = nil
                    if paths.count > 1 { messages[spec.id] = "其余共享已列在侧边栏的网络位置。" }
                } catch {
                    // Mount succeeded independently of the catalog write. Keep the volume
                    // manageable until it is safely ejected, including FTP queue checks.
                    unsaved[spec.id] = volume
                    messages[spec.id] = "已连接，但未能保存卷信息。请在退出 Folio 前卸载并检查连接文件。"
                }
                refresh()
                if !Task.isCancelled, fromSettings || target != nil { open(spec.id, in: target) }
            } catch is CancellationError {
            } catch { messages[spec.id] = error.localizedDescription }
        }
    }

    private func credentials(_ spec: NetworkConnection) async throws -> String? {
        if spec.kind == .ftp && spec.transport == .plain {
            let warning = NSAlert()
            warning.messageText = "使用明文 FTP 连接到 \(spec.host)？"
            warning.informativeText = "账号、密码和文件内容都可能被网络中的其他人读取。建议使用 FTPS。"
            warning.addButton(withTitle: "取消")
            warning.addButton(withTitle: "仍然连接")
            guard warning.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
        }
        guard spec.usesPassword else { return nil }
        if let saved = try await ProfileCredentials.shared.read(spec.account) { return String(decoding: saved, as: UTF8.self) }
        guard spec.kind == .ftp else { return nil }
        let alert = NSAlert()
        alert.messageText = "连接到 \(spec.host)"
        alert.informativeText = "输入 \(spec.user) 的 FTP 密码，仅用于本次连接。"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "连接")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
        return field.stringValue
    }

    func cancel(_ id: UUID) { if !disconnecting.contains(id) { tasks[id]?.cancel() } }

    func disconnect(_ spec: NetworkConnection) {
        refresh()
        let id = spec.id
        guard let volume = mounted[id], !busy(id), connections.contains(spec) else { return }
        messages[id] = nil
        disconnecting.insert(id)
        tasks[id] = Task {
            defer { tasks[id] = nil; disconnecting.remove(id); refresh() }
            do {
                let ftp = spec.kind == .ftp ? FTPControl(spec) : nil
                if let ftp {
                    let status = try await Task.detached { try ftp.queue() }.value
                    guard status.idle else { throw MountFailure.pending }
                }
                guard await FolioContext.initializedShared?.operations.uses(volume) != true,
                      !TerminalSession.uses(volume), !EditableSourceText.uses(volume), !ImageEditActivity.uses(volume)
                else { throw MountFailure.busy }
                try await provider.unmount(volume)
                guard volumes()[volume.path] != volume else { throw MountFailure.busy }
                if let ftp, !(await Task.detached { ftp.stop() }.value) {
                    messages[id] = "卷已卸载，仍在等待 FTP 控制服务退出。"
                }
                if spec.kind != .smb { rmdir(volume.path) }
                queues[id] = nil
            } catch { messages[id] = error.localizedDescription }
        }
    }

    func monitor() async {
        while !Task.isCancelled {
            if !catalog.records.isEmpty { refresh() }
            for spec in catalog.records.map(\.connection) where spec.kind == .ftp && !busy(spec.id) {
                let ftp = FTPControl(spec)
                guard mounted[spec.id] != nil || FileManager.default.fileExists(atPath: ftp.directory) else { continue }
                if mounted[spec.id] == nil {
                    guard volumes()[spec.mountPath] == nil else { continue }
                    saving.insert(spec.id)
                    let retired = await Task.detached { ftp.retireIfUnused() }.value
                    saving.remove(spec.id)
                    if retired {
                        rmdir(spec.mountPath)
                        queues[spec.id] = nil
                    } else { messages[spec.id] = MountFailure.pending.message }
                } else {
                    let status = await Task.detached { try? ftp.queue() }.value
                    if !busy(spec.id), queues[spec.id] != status { queues[spec.id] = status }
                }
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }
}
