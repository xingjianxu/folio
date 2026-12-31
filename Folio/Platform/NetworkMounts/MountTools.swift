import Foundation

struct MountTools: Equatable {
    let fuse: Bool
    let sshfs: String?
    let rclone: String?

    init(files: FileManager = .default) {
        fuse = files.fileExists(atPath: "/Library/Filesystems/macfuse.fs")
        sshfs = ["/usr/local/bin/sshfs", "/opt/homebrew/bin/sshfs"].first(where: files.isExecutableFile)
        rclone = ["/opt/homebrew/bin/rclone-mac", "/usr/local/bin/rclone-mac"].first(where: files.isExecutableFile)
    }

    static var backend: [String] {
        if #available(macOS 26, *) { return ["backend=fskit"] }
        return []
    }

    static let mountError = MountFailure("无法挂载。请在「系统设置 → 通用 → 登录项与扩展 → 文件系统扩展」中启用 macFUSE，再重试。")

    func executable(for kind: NetworkProtocol) throws -> String {
        guard fuse else { throw MountFailure("请安装 macFUSE 并启用文件系统扩展。") }
        if kind == .sftp, let sshfs { return sshfs }
        if kind == .ftp, let rclone { return rclone }
        throw MountFailure(kind == .sftp ? "请安装 sshfs-mac。" : "请安装支持挂载的 gromgit/fuse/rclone-mac。")
    }

    static func sshArguments(_ spec: NetworkConnection) -> [String] {
        let login = spec.user.isEmpty ? "" : spec.user + "@"
        let host = login + spec.endpoint + ":" + spec.directory
        var arguments = ["-f", host, spec.mountPath]
        if let port = spec.port { arguments += ["-p", String(port)] }
        let options = backend + ["ssh_command=/usr/bin/ssh", "StrictHostKeyChecking=ask",
                                 "PermitLocalCommand=no", "ConnectTimeout=20",
                                 "sshfs_sync", "volname=" + spec.name] + (spec.readOnly ? ["ro"] : [])
        for option in options { arguments += ["-o", option] }
        return arguments
    }

    static func prepare(_ url: URL, parent: URL) throws {
        // A clean, private directory only. A foreign mount, a symlink, or even one hidden file is a conflict.
        for path in [parent.path, url.path] {
            var info = stat()
            guard (mkdir(path, 0o700) == 0 || errno == EEXIST), lstat(path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0
            else { throw MountFailure("挂载目录必须为当前用户的私有目录，不能使用符号链接。") }
        }
        guard VolumeReceipt.current()[url.path] == nil, try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty
        else { throw MountFailure("挂载目录已被使用。请先检查其中的文件。") }
    }

    @concurrent
    func connect(_ spec: NetworkConnection, password: String?) async throws -> [String] {
        let tool = try executable(for: spec.kind)
        if spec.readOnly && !Self.backend.isEmpty {
            guard #available(macOS 26.4, *) else {
                throw MountFailure("FSKit 只读挂载需要 macOS 26.4 或更高版本。")
            }
        }
        try Task.checkCancellation()
        let path = spec.mountPath
        guard VolumeReceipt.current()[path] == nil else { throw MountFailure("此路径已有其他挂载。") }
        try Self.prepare(URL(filePath: path), parent: NetworkConnection.mountRoot)
        let process = Process()
        process.executableURL = URL(filePath: tool)
        // Do not inherit rclone remote overrides, logging options or user-provided askpass helpers.
        var environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "SSH_AUTH_SOCK", "TMPDIR", "LANG", "LC_CTYPE"].contains($0.key)
        }
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ftp = spec.kind == .ftp ? FTPControl(spec) : nil
        if let ftp {
            process.arguments = try ftp.arguments()
        } else {
            guard let helper = Bundle.main.executableURL else { throw Self.mountError }
            environment["SSH_ASKPASS"] = helper.path
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["FOLIO_ASKPASS"] = "1"
            process.arguments = Self.sshArguments(spec)
        }
        process.environment = environment
        do {
            try process.run()
            if let ftp { try ftp.mount(password: password ?? "") }
            for _ in 0..<1200 {
                if VolumeReceipt.current()[path] != nil { return [path] }
                try Task.checkCancellation()
                if !process.isRunning {
                    throw MountFailure("SFTP 挂载失败。请检查 SSH 配置、主机指纹和登录信息，并确认已在系统设置中启用 macFUSE 文件系统扩展。")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Self.mountError
        } catch {
            if VolumeReceipt.current()[path] != nil { return [path] }
            if let ftp { ftp.stop() }
            if process.isRunning { process.terminate() }
            rmdir(path)
            throw error
        }
    }

}
