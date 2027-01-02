import Foundation

struct FTPControl {
    struct Queue: Equatable {
        let uploads: Int
        let errors: Int
        var idle: Bool { uploads == 0 && errors == 0 }
        init(_ json: [String: Any], jobs: [[String: Any]] = []) throws {
            guard let cache = json["diskCache"] as? [String: Any],
                  let queued = cache["uploadsQueued"] as? Int,
                  let active = cache["uploadsInProgress"] as? Int,
                  let failed = cache["erroredFiles"] as? Int else { throw MountFailure.pending }
            uploads = max(queued + active, jobs.count)
            errors = failed + jobs.filter { job in
                let tries = job["tries"] as? Int ?? 0
                return tries > 1 || (tries == 1 && job["uploading"] as? Bool == false)
            }.count
        }
    }

    let connection: NetworkConnection
    let directory: String
    let socket: LocalControlSocket
    init(_ spec: NetworkConnection) {
        connection = spec
        directory = "/private/tmp/folio-\(getuid())-\(spec.session.uuidString)"
        socket = LocalControlSocket(path: directory + "/control")
    }

    func arguments() throws -> [String] {
        // mkdir is exclusive. Never follow a pre-existing directory or reuse an orphaned daemon.
        guard mkdir(directory, 0o700) == 0 else {
            throw MountFailure("FTP 会话已存在。请先检查现有卷和上传队列。")
        }
        let cache = URL.cachesDirectory.appending(path: "Folio/FTP/" + connection.session.uuidString)
        return ["rcd", "--config", "/dev/null", "--rc-addr", "unix://" + socket.path, "--rc-no-auth",
                "--cache-dir", cache.path, "--contimeout", "15s", "--timeout", "1m", "--retries", "2"]
    }

    func mount(password: String) throws {
        let spec = connection
        for _ in 0..<100 {
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: socket.path) { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard let types = try socket.post("mount/types")["mountTypes"] as? [String], types.contains("cmount") else {
            throw MountFailure("rclone 缺少 cmount。请安装 gromgit/fuse/rclone-mac。")
        }
        let options: [String: Any] = [
            "host": spec.host, "port": String(spec.port ?? spec.defaultPort),
            "user": spec.guest ? "anonymous" : spec.user, "pass": spec.guest ? "anonymous@" : password,
            "tls": spec.transport == .implicit, "explicit_tls": spec.transport == .explicit
        ]
        do {
            _ = try socket.post("config/create", [
                "name": "folio", "type": "ftp", "parameters": options,
                "opt": ["obscure": true, "noOutput": true]
            ])
            let root = try socket.post("operations/stat", ["fs": spec.remote, "remote": ""])
            guard (root["item"] as? [String: Any])?["IsDir"] as? Bool == true else { throw MountFailure.offline }
        } catch { throw MountFailure("FTP 登录失败。请检查地址、端口、账号、远程目录及 TLS 证书。") }
        try Task.checkCancellation()
        let vfs: [String: Any] = ["CacheMode": "writes", "WriteBack": 500_000_000, "ReadOnly": spec.readOnly,
                                  "DirCacheTime": 3_000_000_000, "Umask": 0o077]
        let optionsForMount: [String: Any] = ["ExtraOptions": MountTools.backend, "VolumeName": spec.name]
        do {
            _ = try socket.post("mount/mount", ["fs": spec.remote, "mountPoint": spec.mountPath,
                                                "mountType": "cmount", "mountOpt": optionsForMount, "vfsOpt": vfs])
        } catch { throw MountTools.mountError }
    }

    func queue() throws -> Queue {
        let stats = try socket.post("vfs/stats", timeout: 4)
        guard let jobs = try socket.post("vfs/queue", timeout: 4)["queue"] as? [[String: Any]]
        else { throw MountFailure.pending }
        return try Queue(stats, jobs: jobs)
    }

    func waitForUploads() throws {
        for _ in 0..<300 {
            try Task.checkCancellation()
            let status = try queue()
            if status.idle { return }
            // rclone keeps a failed upload in the queue while it retries.
            // Never confirm the write before both the retry and the remote check succeed.
            guard status.uploads > 0 else { throw MountFailure.pending }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw MountFailure.pending
    }

    func verify(_ url: URL, removed: Bool = false) throws {
        try waitForUploads()
        try compare(url, removed: removed)
    }

    /// operations/* bypasses the VFS cache. Compare bytes even when the server lacks HASH.
    private func compare(_ url: URL, removed: Bool) throws {
        try Task.checkCancellation()
        let prefix = (connection.mountPath + "/").utf8
        let path = url.path.utf8
        guard path.starts(with: prefix) else { throw MountFailure.offline }
        let relative = String(decoding: path.dropFirst(prefix.count), as: UTF8.self)
        let parameters = ["fs": connection.remote, "remote": relative]
        let result = try socket.post("operations/stat", parameters)
        if removed {
            guard result["item"] is NSNull else { throw MountFailure.pending }
            return
        }
        let info = try LocalFiles.metadata(url)
        guard let item = result["item"] as? [String: Any] else { throw MountFailure.pending }
        if info.st_mode & S_IFMT == S_IFDIR {
            guard item["IsDir"] as? Bool == true else { throw MountFailure.pending }
            for child in try LocalFiles.children(of: url) { try compare(child, removed: false) }
        } else {
            guard item["Size"] as? Int64 == info.st_size else { throw MountFailure.pending }
            let hash = try socket.post("operations/hashsumfile", [
                "fs": connection.remote, "remote": relative, "hashType": "sha256", "download": true
            ], timeout: 600)
            let local = try FileTransfer.digest(url).map { String(format: "%02x", $0) }.joined()
            guard hash["hash"] as? String == local else { throw MountFailure.pending }
        }
    }

    /// Finder can unmount a volume while Folio is not running. Only retire a
    /// controller when its own mount list is empty and no writes remain.
    func retireIfUnused() -> Bool {
        if let mounts = try? socket.post("mount/listmounts", timeout: 2)["mountPoints"] as? [Any] {
            guard mounts.isEmpty,
                  let active = try? socket.post("vfs/list", timeout: 2)["vfses"] as? [String],
                  active.isEmpty || (try? queue())?.idle == true else { return false }
            return stop()
        }
        return cleanOrphan()
    }

    private func cleanOrphan() -> Bool {
        var folder = stat()
        guard lstat(directory, &folder) == 0 else { return errno == ENOENT }
        guard folder.st_mode & S_IFMT == S_IFDIR, folder.st_uid == getuid(), folder.st_mode & 0o077 == 0,
              socket.removeIfOrphaned() else { return false }
        return rmdir(directory) == 0 || errno == ENOENT
    }

    @discardableResult
    func stop() -> Bool {
        _ = try? socket.post("core/quit", timeout: 2)
        for _ in 0..<25 {
            if cleanOrphan() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }
}
