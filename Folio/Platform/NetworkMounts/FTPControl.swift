import Foundation

struct FTPControl: Sendable {
    struct VFSStatsResponse: Decodable, Sendable {
        struct DiskCache: Decodable, Sendable {
            let uploadsQueued: Int
            let uploadsInProgress: Int
            let erroredFiles: Int
        }
        let diskCache: DiskCache?
    }

    struct VFSQueueResponse: Decodable, Sendable {
        struct QueueJob: Decodable, Sendable {
            let tries: Int?
            let uploading: Bool?
        }
        let queue: [QueueJob]?
    }

    struct MountTypesResponse: Decodable, Sendable {
        let mountTypes: [String]?
    }

    struct ConfigCreateRequest: Encodable, Sendable {
        struct Parameters: Encodable, Sendable {
            let host: String
            let port: String
            let user: String
            let pass: String
            let tls: Bool
            let explicit_tls: Bool
        }
        struct Options: Encodable, Sendable {
            let obscure: Bool
            let noOutput: Bool
        }
        let name: String
        let type: String
        let parameters: Parameters
        let opt: Options
    }

    struct RemotePathRequest: Encodable, Sendable {
        let fs: String
        let remote: String
    }

    struct StatResponse: Decodable, Sendable {
        struct Item: Decodable, Sendable {
            let IsDir: Bool?
            let Size: Int64?
        }
        enum CodingKeys: String, CodingKey { case item }
        let hasItemKey: Bool
        let item: Item?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hasItemKey = container.contains(.item)
            if hasItemKey {
                item = try container.decodeNil(forKey: .item) ? nil : try container.decode(Item.self, forKey: .item)
            } else {
                item = nil
            }
        }
    }

    struct MountRequest: Encodable, Sendable {
        struct MountOptions: Encodable, Sendable {
            let ExtraOptions: [String]
            let VolumeName: String
        }
        struct VFSOptions: Encodable, Sendable {
            let CacheMode: String
            let WriteBack: Int64
            let ReadOnly: Bool
            let DirCacheTime: Int64
            let Umask: Int
        }
        let fs: String
        let mountPoint: String
        let mountType: String
        let mountOpt: MountOptions
        let vfsOpt: VFSOptions
    }

    struct HashsumFileRequest: Encodable, Sendable {
        let fs: String
        let remote: String
        let hashType: String
        let download: Bool
    }

    struct HashsumFileResponse: Decodable, Sendable {
        let hash: String?
    }

    struct ListMountsResponse: Decodable, Sendable {
        struct Entry: Decodable, Sendable {}
        let mountPoints: [Entry]?
    }

    struct VFSListResponse: Decodable, Sendable {
        let vfses: [String]?
    }

    struct Queue: Equatable, Sendable {
        let uploads: Int
        let errors: Int
        var idle: Bool { uploads == 0 && errors == 0 }

        init(stats: VFSStatsResponse, jobs: [VFSQueueResponse.QueueJob] = []) throws {
            guard let cache = stats.diskCache else { throw MountFailure.pending }
            uploads = max(cache.uploadsQueued + cache.uploadsInProgress, jobs.count)
            errors = cache.erroredFiles + jobs.filter { job in
                let tries = job.tries ?? 0
                return tries > 1 || (tries == 1 && job.uploading == false)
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

    func mount(password: String) async throws {
        let spec = connection
        for _ in 0..<100 {
            try Task.checkCancellation()
            let exists = await BlockingIO.run(queue: .transfer) { [path = socket.path] in
                FileManager.default.fileExists(atPath: path)
            }
            if exists { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let typesResponse = try await socket.post("mount/types", as: MountTypesResponse.self)
        guard typesResponse.mountTypes?.contains("cmount") == true else {
            throw MountFailure("rclone 缺少 cmount。请安装 gromgit/fuse/rclone-mac。")
        }
        let configRequest = ConfigCreateRequest(
            name: "folio",
            type: "ftp",
            parameters: .init(
                host: spec.host,
                port: String(spec.port ?? spec.defaultPort),
                user: spec.guest ? "anonymous" : spec.user,
                pass: spec.guest ? "anonymous@" : password,
                tls: spec.transport == .implicit,
                explicit_tls: spec.transport == .explicit
            ),
            opt: .init(obscure: true, noOutput: true)
        )
        do {
            _ = try await socket.post("config/create", configRequest, as: LocalControlSocket.EmptyResponse.self)
            let root = try await socket.post("operations/stat", RemotePathRequest(fs: spec.remote, remote: ""), as: StatResponse.self)
            guard root.item?.IsDir == true else { throw MountFailure.offline }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MountFailure("FTP 登录失败。请检查地址、端口、账号、远程目录及 TLS 证书。")
        }
        try Task.checkCancellation()
        let mountRequest = MountRequest(
            fs: spec.remote,
            mountPoint: spec.mountPath,
            mountType: "cmount",
            mountOpt: .init(ExtraOptions: MountTools.backend, VolumeName: spec.name),
            vfsOpt: .init(CacheMode: "writes", WriteBack: 500_000_000, ReadOnly: spec.readOnly,
                          DirCacheTime: 3_000_000_000, Umask: 0o077)
        )
        do {
            _ = try await socket.post("mount/mount", mountRequest, as: LocalControlSocket.EmptyResponse.self)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MountTools.mountError
        }
    }

    func queue() async throws -> Queue {
        let stats = try await socket.post("vfs/stats", as: VFSStatsResponse.self, timeout: 4)
        let queueResponse = try await socket.post("vfs/queue", as: VFSQueueResponse.self, timeout: 4)
        guard let jobs = queueResponse.queue else { throw MountFailure.pending }
        return try Queue(stats: stats, jobs: jobs)
    }

    func waitForUploads() async throws {
        for _ in 0..<300 {
            try Task.checkCancellation()
            let status = try await queue()
            if status.idle { return }
            // rclone keeps a failed upload in the queue while it retries.
            // Never confirm the write before both the retry and the remote check succeed.
            guard status.uploads > 0 else { throw MountFailure.pending }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw MountFailure.pending
    }

    func verify(_ url: URL, removed: Bool = false) async throws {
        try await waitForUploads()
        try await compare(url, removed: removed)
    }

    /// operations/* bypasses the VFS cache. Compare bytes even when the server lacks HASH.
    private func compare(_ url: URL, removed: Bool) async throws {
        try Task.checkCancellation()
        guard let relative = VolumeReceipt.relativePath(url.path, under: connection.mountPath)
        else { throw MountFailure.offline }
        let result = try await socket.post("operations/stat", RemotePathRequest(fs: connection.remote, remote: relative), as: StatResponse.self)
        if removed {
            guard result.hasItemKey && result.item == nil else { throw MountFailure.pending }
            return
        }
        let info = try await BlockingIO.run(queue: .transfer) { try LocalFiles.metadata(url) }
        guard let item = result.item else { throw MountFailure.pending }
        if info.st_mode & S_IFMT == S_IFDIR {
            guard item.IsDir == true else { throw MountFailure.pending }
            let children = try await BlockingIO.run(queue: .transfer) { try LocalFiles.children(of: url) }
            for child in children {
                try await compare(child, removed: false)
            }
        } else {
            guard item.Size == info.st_size else { throw MountFailure.pending }
            let hash = try await socket.post(
                "operations/hashsumfile",
                HashsumFileRequest(fs: connection.remote, remote: relative, hashType: "sha256", download: true),
                as: HashsumFileResponse.self,
                timeout: 600
            )
            let local = try await BlockingIO.run(queue: .transfer) {
                try FileTransfer.digest(url).map { String(format: "%02x", $0) }.joined()
            }
            guard hash.hash == local else { throw MountFailure.pending }
        }
    }

    /// Finder can unmount a volume while Folio is not running. Only retire a
    /// controller when its own mount list is empty and no writes remain.
    func retireIfUnused() async -> Bool {
        if let list = try? await socket.post("mount/listmounts", as: ListMountsResponse.self, timeout: 2),
           let mounts = list.mountPoints {
            guard mounts.isEmpty,
                  let activeList = try? await socket.post("vfs/list", as: VFSListResponse.self, timeout: 2),
                  let active = activeList.vfses else { return false }
            if !active.isEmpty {
                guard (try? await queue())?.idle == true else { return false }
            }
            return await stop()
        }
        return await BlockingIO.run(queue: .transfer) { cleanOrphan() }
    }

    private func cleanOrphan() -> Bool {
        var folder = stat()
        guard lstat(directory, &folder) == 0 else { return errno == ENOENT }
        guard folder.st_mode & S_IFMT == S_IFDIR, folder.st_uid == getuid(), folder.st_mode & 0o077 == 0,
              socket.removeIfOrphaned() else { return false }
        return rmdir(directory) == 0 || errno == ENOENT
    }

    @discardableResult
    func stop() async -> Bool {
        _ = try? await socket.post("core/quit", as: LocalControlSocket.EmptyResponse.self, timeout: 2)
        for _ in 0..<25 {
            if await BlockingIO.run(queue: .transfer, { cleanOrphan() }) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
