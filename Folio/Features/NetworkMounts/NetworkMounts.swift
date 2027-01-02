import AppKit
import Observation

protocol NetworkCredentials: Actor {
    func read(_ account: ProfileCredentials.Account) throws -> Data?
    func save(_ secret: Data, for account: ProfileCredentials.Account) throws
    func remove(_ account: ProfileCredentials.Account) throws
}

extension ProfileCredentials: NetworkCredentials {}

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
    private let secrets: any NetworkCredentials
    private let volumes: () -> [String: VolumeReceipt]
    private var catalog: NetworkCatalog
    private var mounted = [UUID: VolumeReceipt]()
    private var unsaved = [UUID: [VolumeReceipt]]()
    private var tasks = [UUID: Task<Void, Never>]()
    private var saving = Set<UUID>()
    private(set) var disconnecting = Set<UUID>()
    private(set) var messages = [UUID: String]()
    private(set) var queues = [UUID: FTPControl.Queue]()
    private(set) var tools = MountTools()
    var showSettings = false
    private let route: (UUID) -> Void
    var unreadable: Bool { catalog.unreadable }
    var canAdd: Bool { !unreadable && settings.readError == nil }
    var canTerminate: Bool {
        tasks.isEmpty && saving.isEmpty && unsaved.keys.allSatisfy { mounted[$0] == nil }
    }

    init(directory: URL, settings: SettingsStore, provider: any NetworkMountProvider = SystemMountProvider(),
         secrets: any NetworkCredentials = ProfileCredentials.shared,
         volumes: @escaping () -> [String: VolumeReceipt] = VolumeReceipt.current,
         route: @escaping (UUID) -> Void = { MainWindowPolicy.shared.route(.networkVolume($0)) }) {
        self.route = route
        self.settings = settings
        self.provider = provider
        self.secrets = secrets
        self.volumes = volumes
        catalog = NetworkCatalog(directory: directory)
        refresh()
    }

    var connections: [NetworkConnection] {
        catalog.records.map(\.connection).filter { $0.profile == settings.active.id }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var sidebarConnections: [NetworkConnection] {
        var paths = Set<String>()
        return connections.filter { spec in
            guard let path = mounted[spec.id]?.path else { return true }
            return paths.insert(path).inserted
        }
    }

    func refresh() {
        let current = volumes()
        var live = [UUID: VolumeReceipt]()
        var entries = [String: NetworkVolumes.Entry]()
        for record in catalog.records {
            // NetFS can mount several shares at once. Keep every path protected,
            // and promote the next live share as each one is ejected.
            for volume in unsaved[record.id] ?? record.volumes {
                let matches = current[volume.path] == volume
                if matches && live[record.id] == nil { live[record.id] = volume }
                if matches || entries[volume.path] == nil {
                    entries[volume.path] = .init(connection: record.connection, volume: volume)
                }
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
        guard settings.active.id == spec.profile, !busy(spec.id) else { throw MountFailure.busy }
        guard mounted[spec.id] == nil else { throw MountFailure("请先卸载网络卷，再修改或删除连接。") }
        if let old = catalog.records.first(where: { $0.id == spec.id })?.connection {
            guard old.profile == spec.profile else { throw MountFailure.offline }
            if old.kind == .ftp && FileManager.default.fileExists(atPath: FTPControl(old).directory) {
                throw MountFailure.pending
            }
        }
    }

    private func checkName(_ spec: NetworkConnection) throws {
        if spec.kind != .smb {
            guard NetworkConnection.isMountName(spec.name), spec.name.range(of: ",", options: .literal) == nil
            else { throw MountFailure("连接名不能作为挂载目录名称。请修改连接名。") }
        }
        let duplicate = catalog.records.contains {
            $0.id != spec.id && $0.connection.name.caseInsensitiveCompare(spec.name) == .orderedSame
        }
        if duplicate { throw MountFailure("已有同名连接。请使用唯一的连接名。") }
    }

    @discardableResult
    func save(_ draft: NetworkConnection, password: String?) async throws -> NetworkConnection {
        var spec = try draft.validated()
        try checkEditable(spec)
        try checkName(spec)
        try settings.persistProfile()
        let previous = catalog.records.first { $0.id == spec.id }
        let old = previous?.connection
        let changed = old.map { !$0.sameAccount(as: spec) } ?? false
        let replacing = spec.usesPassword && password?.isEmpty == false
        spec.credentialID = changed || replacing ? UUID() : old?.credentialID
        if let old, changed || old.directory != spec.directory { spec.session = UUID() }
        saving.insert(spec.id)
        defer { saving.remove(spec.id) }

        // Never overwrite an existing secret in place. A failed catalog write
        // must leave the previous endpoint and its credential usable together.
        try catalog.checkCurrent()
        if replacing, let password {
            try await secrets.save(Data(password.utf8), for: spec.account)
        }
        do {
            guard settings.active.id == spec.profile else { throw MountFailure.offline }
            try checkName(spec)
            try catalog.update(spec.id, to: .init(connection: spec))
            if let old, old.usesPassword, old.account != spec.account {
                do { try await secrets.remove(old.account) }
                catch {
                    try catalog.update(spec.id, to: previous)
                    throw error
                }
            }
        } catch {
            if replacing, !catalog.records.contains(where: { $0.connection.account == spec.account }) {
                try await secrets.remove(spec.account)
            }
            throw error
        }
        messages[spec.id] = nil
        return spec
    }

    func remove(_ spec: NetworkConnection, passwordOnly: Bool = false) async throws {
        try checkEditable(spec)
        guard connections.contains(spec) else { throw MountFailure.offline }
        saving.insert(spec.id)
        defer { saving.remove(spec.id) }
        let previous = catalog.records.first { $0.id == spec.id }
        if passwordOnly { try catalog.checkCurrent() }
        else { try catalog.update(spec.id, to: nil) }
        if spec.usesPassword {
            do { try await secrets.remove(spec.account) }
            catch {
                if !passwordOnly { try catalog.update(spec.id, to: previous) }
                throw error
            }
        }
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

    func connect(_ spec: NetworkConnection, in target: BrowserState? = nil,
                 onIssue: ((String) -> Void)? = nil) {
        refresh()
        guard !busy(spec.id), connections.contains(spec) else { return }
        if mounted[spec.id] != nil { open(spec.id, in: target); return }
        messages[spec.id] = nil
        let fromSettings = target == nil
        tasks[spec.id] = Task { [weak target] in
            defer { tasks[spec.id] = nil }
            do {
                try checkName(spec)
                if spec.kind != .smb && provider is SystemMountProvider {
                    _ = try tools.executable(for: spec.kind)
                }
                let password = try await credentials(spec)
                try Task.checkCancellation()
                guard connections.contains(spec) else { throw CancellationError() }
                if spec.kind != .smb && volumes()[spec.mountPath] != nil {
                    throw MountFailure("此路径已有其他挂载。")
                }
                let paths = try await provider.mount(spec, password: password)
                let current = volumes()
                let receipts = paths.compactMap { current[$0] }.filter { volume in
                    volume.valid && (spec.kind == .smb ? volume.path.hasPrefix("/Volumes/") : volume.path == spec.mountPath)
                }
                guard let volume = receipts.first else { throw MountFailure.offline }
                let record = NetworkCatalog.Record(connection: spec, receipt: volume,
                    otherShares: receipts.count > 1 ? Array(receipts.dropFirst()) : nil)
                do {
                    try catalog.update(spec.id, to: record)
                    unsaved[spec.id] = nil
                    if receipts.count > 1 { messages[spec.id] = "其余共享已列在侧边栏的网络位置。请逐个卸载。" }
                } catch {
                    // Mount succeeded independently of the catalog write. Keep the volume
                    // manageable until it is safely ejected, including FTP queue checks.
                    unsaved[spec.id] = receipts
                    let message = "已连接，但未能保存卷信息。请在退出 Folio 前卸载并检查连接文件。"
                    messages[spec.id] = message
                    onIssue?(message)
                }
                refresh()
                if !Task.isCancelled, fromSettings || target != nil { open(spec.id, in: target) }
            } catch is CancellationError {
            } catch {
                let message = error.localizedDescription
                messages[spec.id] = message
                onIssue?(message)
            }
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
        if let saved = try await secrets.read(spec.account) { return String(decoding: saved, as: UTF8.self) }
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
            for record in catalog.records where record.connection.kind == .ftp && !busy(record.id) {
                let spec = record.connection
                let ftp = FTPControl(spec)
                guard mounted[spec.id] != nil || FileManager.default.fileExists(atPath: ftp.directory) else { continue }
                if mounted[spec.id] == nil {
                    saving.insert(spec.id)
                    let retired = await Task.detached { ftp.retireIfUnused() }.value
                    saving.remove(spec.id)
                    if retired {
                        if let receipt = record.receipt, volumes()[receipt.path] == nil { rmdir(receipt.path) }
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
