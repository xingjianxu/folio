import Foundation

enum NetworkProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case smb = "SMB", ftp = "FTP", sftp = "SFTP"
    var id: Self { self }
}

enum FTPTransport: String, Codable, CaseIterable, Identifiable, Sendable {
    case explicit, implicit, plain
    var id: Self { self }
    var label: String {
        switch self {
        case .explicit: "显式 TLS（FTPS）"
        case .implicit: "隐式 TLS（FTPS）"
        case .plain: "明文 FTP"
        }
    }
}

struct MountFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    static let offline = MountFailure("卷已卸载或身份已改变。请重新连接后再试。")
    static let busy = MountFailure("卷正在使用中。请先完成文件任务、保存编辑并关闭相关终端。")
    static let pending = MountFailure("FTP 仍有未完成的上传或无法核实远端内容。已停止操作，请保留缓存和源文件。")
}

/// Only connection metadata is Codable. Passwords and interactive prompts never enter this type.
struct NetworkConnection: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let profile: UUID
    var name = ""
    var kind = NetworkProtocol.smb
    var host = ""
    var port: Int?
    var user = ""
    var guest = false
    var directory = ""
    var transport = FTPTransport.explicit
    var readOnly = false

    var defaultPort: Int {
        switch kind {
        case .smb: 445
        case .sftp: 22
        case .ftp: transport == .implicit ? 990 : 21
        }
    }
    // A replacement secret is written under a new key before the catalog switches
    // to it. Older catalogs used the connection ID directly.
    var credentialID: UUID?
    var account: ProfileCredentials.Account { .init(profile: profile, connection: credentialID ?? id) }
    var usesPassword: Bool { kind != .sftp && !guest && !user.isEmpty }
    var remote: String { "folio:" + directory }
    static let mountRoot = URL.homeDirectory.appending(path: "Volumes", directoryHint: .isDirectory)
    var mountPath: String { Self.mountRoot.path + "/" + name }

    static func isMountName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." &&
            name.rangeOfCharacter(from: CharacterSet(charactersIn: "/").union(.controlCharacters)) == nil
    }
    var session = UUID()
    var endpoint: String { host.contains(":") ? "[\(host)]" : host }
    var smbURL: URL? {
        var parts = URLComponents()
        parts.scheme = "smb"
        parts.host = endpoint
        parts.port = port
        parts.path = directory.isEmpty ? "" : "/" + directory
        return parts.url
    }

    func sameAccount(as other: Self) -> Bool {
        profile == other.profile && id == other.id && kind == other.kind &&
        user == other.user && host == other.host && port == other.port &&
        guest == other.guest && transport == other.transport
    }

    static func validHost(_ host: String) -> Bool {
        if host.contains(":") {
            var address = in6_addr()
            return inet_pton(AF_INET6, host, &address) == 1
        }
        return !host.isEmpty && !host.hasPrefix("-") && host != "." && host != ".." &&
            host.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
    }

    /// Accept a pasted server URL without silently changing protocol, TLS policy
    /// or a separately entered field. Credentials never belong in the address.
    private mutating func unpackAddress() throws {
        guard let prefix = host.range(of: "://") else { return }
        // Decode the original path once. URLComponents re-escapes existing %20
        // sequences when the same path also contains unescaped Unicode.
        let pathStart = host[prefix.upperBound...].firstIndex(of: "/") ?? host.endIndex
        guard let parts = URLComponents(string: host), let scheme = parts.scheme?.lowercased(),
              scheme == kind.rawValue.lowercased() || (kind == .ftp && scheme == "ftps" && transport != .plain),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              var server = parts.host, !server.isEmpty,
              let path = String(host[pathStart...]).removingPercentEncoding else {
            throw MountFailure("请检查协议和地址。请在身份验证中填写账号，不要在地址中包含用户名或密码。")
        }
        if server.hasPrefix("["), server.hasSuffix("]") { server = String(server.dropFirst().dropLast()) }
        if let number = parts.port {
            guard port == nil || port == number else { throw MountFailure("地址中的端口与填写的端口不一致。") }
            port = number
        }
        if !path.isEmpty {
            let share = kind == .smb ? path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) : path
            guard directory.isEmpty || directory == share else { throw MountFailure("地址中的路径与填写的共享或目录不一致。") }
            directory = share
        }
        host = server
    }

    func validated() throws -> Self {
        var value = self
        value.host = host.trimmingCharacters(in: .whitespaces)
        value.name = name.trimmingCharacters(in: .whitespaces)
        value.user = user.trimmingCharacters(in: .whitespaces)
        try value.unpackAddress()
        if value.name.isEmpty { value.name = value.host }
        guard Self.validHost(value.host), (1...65535).contains(value.port ?? value.defaultPort),
              [name, host, user, value.host, value.directory].allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              !value.name.contains("/"), !value.name.contains(","), value.name.utf8.count <= 100,
              !value.directory.split(separator: "/").contains("..") else {
            throw MountFailure("请检查名称、主机、端口和远程路径。主机只填写域名、IP 或 SSH 别名。")
        }
        if kind != .ftp { value.transport = .explicit }
        if kind == .sftp {
            value.guest = false
            guard !value.user.hasPrefix("-"),
                  value.user.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else {
                throw MountFailure("SSH 用户名无效。也可以留空沿用 SSH 配置。")
            }
        }
        if value.guest { value.user = "" }
        if kind != .sftp && value.user.contains(":") { throw MountFailure("用户名中不能包含密码。") }
        if kind == .ftp && !value.guest && value.user.isEmpty { throw MountFailure("请填写 FTP 用户名或选择匿名登录。") }
        if kind == .smb {
            value.directory = value.directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !value.directory.contains("/"), value.smbURL != nil else {
                throw MountFailure("请输入一个共享名称，或留空以便连接时选择。")
            }
        }
        return value
    }
}

/// Local state is deliberately excluded from settings exchange and profile exports.
struct NetworkCatalog {
    struct Record: Codable, Equatable, Identifiable {
        var connection: NetworkConnection
        var receipt: VolumeReceipt?
        var otherShares: [VolumeReceipt]?
        var id: UUID { connection.id }
        var volumes: [VolumeReceipt] { [receipt].compactMap { $0 } + (otherShares ?? []) }
        var validReceipt: Bool {
            guard let receipt else { return otherShares == nil }
            if connection.kind != .smb {
                return otherShares == nil && receipt.valid && receipt.path == connection.mountPath
            }
            return volumes.allSatisfy { $0.valid && $0.path.hasPrefix("/Volumes/") } &&
                Set(volumes.map(\.path)).count == volumes.count
        }
    }

    private let url: URL
    private var original: Data?
    private(set) var records = [Record]()
    private(set) var unreadable = false

    init(directory: URL) {
        url = directory.appending(path: "network-connections.json")
        do {
            let bytes = try Data(contentsOf: url)
            let values = try JSONDecoder().decode([Record].self, from: bytes)
            guard Set(values.map(\.id)).count == values.count,
                  try values.allSatisfy({ try $0.connection.validated() == $0.connection &&
                      ($0.connection.kind != .smb || $0.validReceipt) })
            else { throw MountFailure.offline }
            original = bytes
            // A saved connection is usable even if its previous mount no longer applies.
            records = values.map { $0.validReceipt ? $0 : Record(connection: $0.connection) }
        } catch CocoaError.fileReadNoSuchFile {
        } catch { unreadable = true }
    }

    func checkCurrent() throws {
        let existing: Data?
        do { existing = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { existing = nil }
        guard !unreadable, existing == original else {
            throw MountFailure("网络连接文件已更改或损坏，请检查后重新打开 Folio。")
        }
    }

    mutating func update(_ id: UUID, to record: Record?) throws {
        try checkCurrent()
        var next = records
        if let index = next.firstIndex(where: { $0.id == id }) { next.remove(at: index) }
        if let record {
            guard record.id == id, record.validReceipt, try record.connection.validated() == record.connection else { throw MountFailure.offline }
            next.append(record)
        }
        let data = try JSONEncoder().encode(next)
        try data.write(to: url, options: original == nil ? .withoutOverwriting : .atomic)
        original = data
        records = next
    }
}
