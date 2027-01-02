import Foundation

struct MountTools: Equatable, Sendable {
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

    static func prepare(_ url: URL, parent: URL, reusing: Bool = false) throws {
        var info = stat()
        guard (mkdir(parent.path, 0o700) == 0 || errno == EEXIST), lstat(parent.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o022 == 0
        else { throw MountFailure("挂载目录的上级必须由当前用户拥有，且不能是符号链接或允许其他用户写入。") }
        if mkdir(url.path, 0o700) == 0 { return }
        guard errno == EEXIST else { throw LocalFiles.error() }
        // Finder can eject a Folio volume and leave its empty mount directory behind.
        guard reusing, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              VolumeReceipt.at(url.path) == nil,
              try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty
        else { throw MountFailure("挂载路径已被占用。请检查该路径后重试。") }
    }

    func connect(_ spec: NetworkConnection, password: String?) async throws -> [String] {
        let tool = try executable(for: spec.kind)
        if spec.readOnly && !Self.backend.isEmpty {
            guard #available(macOS 26.4, *) else {
                throw MountFailure("FSKit 只读挂载需要 macOS 26.4 或更高版本。")
            }
        }
        try Task.checkCancellation()
        let path = spec.mountPath
        let ftp = spec.kind == .ftp ? FTPControl(spec) : nil
        let process = try await BlockingIO.run(queue: .transfer) { () -> Process in
            guard VolumeReceipt.at(path) == nil else { throw MountFailure("此路径已有其他挂载。") }
            let url = URL(filePath: path, directoryHint: .isDirectory)
            let reusing = NetworkVolumes.known(url)?.connection.id == spec.id
            try Self.prepare(url, parent: NetworkConnection.mountRoot, reusing: reusing)
            var launched = false
            defer { if !launched { rmdir(path) } }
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
            try process.run()
            launched = true
            return process
        }
        do {
            if let ftp { try await ftp.mount(password: password ?? "") }
            for _ in 0..<1200 {
                let mounted = await BlockingIO.run(queue: .transfer) { VolumeReceipt.at(path) != nil }
                if mounted { return [path] }
                try Task.checkCancellation()
                if !process.isRunning {
                    throw MountFailure("SFTP 挂载失败。请检查 SSH 配置、主机指纹和登录信息，并确认已在系统设置中启用 macFUSE 文件系统扩展。")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Self.mountError
        } catch {
            if await BlockingIO.run(queue: .transfer, { VolumeReceipt.at(path) != nil }) { return [path] }
            if let ftp { await ftp.stop() }
            if process.isRunning { process.terminate() }
            await BlockingIO.runNoThrow(queue: .transfer) { _ = rmdir(path) }
            throw error
        }
    }
}
