import Foundation
import Testing
@testable import Folio

@MainActor @Suite(.timeLimit(.minutes(1)))
struct NetworkMountTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func setup() throws -> SettingsStore {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return SettingsStore(url: root.appending(path: "settings.json"))
    }

    @Test func aliasesFollowQuotedIncludesIgnorePatternsAndTerminateCycles() throws {
        _ = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "server files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("""
        Host alpha beta !private prod-* host?
            HostName hidden.example
        Include "server files/*.conf"
        Match exec "never run"
        Host ALPHA
        """.utf8).write(to: root.appending(path: "config"))
        try Data("host=jump # not an alias\nInclude config\nHost *\n".utf8).write(to: folder.appending(path: "1.conf"))
        try Data("Host \"test-2\" foo.bar".utf8).write(to: folder.appending(path: "2.conf"))
        #expect(SSHHosts.read(directory: root) == ["alpha", "beta", "jump", "test-2", "foo.bar"])
    }

    @Test func endpointValidationPreservesAliasAndDoesNotOverrideSSHConfig() throws {
        let profile = UUID()
        let spec = try NetworkConnection(profile: profile, kind: .sftp, host: "jump", directory: "docs/我的 文件").validated()
        let args = MountTools.sshArguments(spec)
        #expect(args.contains("jump:docs/我的 文件"))
        #expect(!args.contains("-p"))
        #expect(args.contains("StrictHostKeyChecking=ask"))
        #expect(args.contains("ssh_command=/usr/bin/ssh"))
        for host in ["-F", "host,o=bad", "a@evil", "user:password@host", "host\n-o", "name:22", "x y"] {
            #expect(throws: MountFailure.self) { try NetworkConnection(profile: profile, kind: .sftp, host: host).validated() }
        }
        #expect(throws: MountFailure.self) { try NetworkConnection(profile: profile, host: "host", port: 0).validated() }
        #expect(throws: MountFailure.self) { try NetworkConnection(profile: profile, host: "host", directory: "../x").validated() }
        let smb = try NetworkConnection(profile: profile, host: "nas.local.", user: "user", directory: "Shared #1").validated()
        #expect(smb.smbURL?.path == "/Shared #1")
        #expect(smb.smbURL?.user == nil)
        #expect(smb.smbURL?.password == nil)
        #expect(NetworkConnection(profile: profile, host: "nas").smbURL?.path.isEmpty == true)
        #expect(NetworkConnection(profile: profile, kind: .ftp).transport == .explicit)
        #expect(NetworkConnection(profile: profile, kind: .ftp, transport: .implicit).defaultPort == 990)
    }

    @Test func savedConnectionsSurviveRestartAndFollowProfilesWithoutSecrets() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let mounts = NetworkMounts(directory: root, settings: settings)
        let spec = try NetworkConnection(profile: settings.active.id, kind: .sftp, host: "dev").validated()
        try await mounts.save(spec, password: "must-never-persist")
        let reopened = SettingsStore(url: root.appending(path: "settings.json"))
        let next = NetworkMounts(directory: root, settings: reopened)
        #expect(next.connections == [spec])
        let json = try String(contentsOf: root.appending(path: "network-connections.json"), encoding: .utf8)
        #expect(!json.contains("must-never-persist"))
        #expect(!json.contains("password"))
        #expect(!String(decoding: try reopened.document.json(), as: UTF8.self).contains(spec.id.uuidString))
        try reopened.createProfile(name: "Team")
        #expect(next.connections.isEmpty)
        try reopened.selectProfile(spec.profile)
        var edit = spec
        edit.name = "renamed"
        try await next.save(edit, password: nil)
        #expect(next.connections == [edit])
        try await next.remove(edit)
        #expect(next.connections.isEmpty)
    }

    @Test func malformedCatalogAndConcurrentDiskEditAreNeverOverwritten() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let mounts = NetworkMounts(directory: root, settings: settings)
        let spec = NetworkConnection(profile: settings.active.id, host: "nas")
        let url = root.appending(path: "network-connections.json")
        try Data("broken".utf8).write(to: url)
        await #expect(throws: MountFailure.self) { try await mounts.save(spec, password: nil) }
        let damaged = NetworkMounts(directory: root, settings: settings)
        #expect(damaged.unreadable)
        await #expect(throws: MountFailure.self) { try await damaged.save(spec, password: nil) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "broken")
    }

    @Test func privateMountPointsRejectNonemptyDirectoriesAndSymlinks() throws {
        let folder = root.appending(path: "mount")
        defer { try? FileManager.default.removeItem(at: root) }
        try MountTools.prepare(folder, parent: root)
        let file = folder.appending(path: ".hidden")
        try Data("keep".utf8).write(to: file)
        #expect(throws: MountFailure.self) { try MountTools.prepare(folder, parent: root) }
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(throws: MountFailure.self) { try MountTools.prepare(link, parent: root) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
    }

    @Test func uploadsRequireAllCountersAndEmptyQueue() throws {
        for value in ["uploadsQueued", "uploadsInProgress", "erroredFiles"] {
            var counters = ["uploadsQueued": 0, "uploadsInProgress": 0, "erroredFiles": 0]
            #expect(try FTPControl.Queue(["diskCache": counters]).idle)
            counters[value] = 1
            #expect(try !FTPControl.Queue(["diskCache": counters]).idle)
            counters[value] = nil
            #expect(throws: MountFailure.self) { try FTPControl.Queue(["diskCache": counters]) }
        }
        #expect(throws: MountFailure.self) { try FTPControl.Queue([:]) }
        let spec = NetworkConnection(profile: UUID(), kind: .ftp, host: "ftp.invalid", user: "test")
        let remote = FTPControl(spec)
        let args = try remote.arguments()
        defer { remote.stop() }
        #expect(args.contains("unix://" + remote.socket.path))
        #expect(!args.contains(spec.host))
        #expect(!args.contains(spec.user))
        #expect(throws: MountFailure.self) { try remote.arguments() }
        #expect(throws: MountFailure.self) { try remote.queue() }
    }

    @Test func exclusiveCopyPreservesOriginalAndRefusesExistingDestination() throws {
        _ = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source")
        let file = root.appending(path: "新文件")
        let data = Data(repeating: 42, count: (1 << 20) + 3)
        try data.write(to: source)
        try NetworkFileSafety.exclusiveCopy(source, to: file, permissions: 0o600)
        #expect(try Data(contentsOf: source) == data)
        #expect(try Data(contentsOf: file) == data)
        try Data("new".utf8).write(to: source)
        #expect(throws: DirectoryFailure.self) {
            try NetworkFileSafety.exclusiveCopy(source, to: file, permissions: 0o600)
        }
        #expect(try Data(contentsOf: file) == data)
    }

    private final class Provider: NetworkMountProvider {
        var count = 0
        var volumes = [String: VolumeReceipt]()
        var wait = false
        func mount(_ connection: NetworkConnection, password: String?) async throws -> [String] {
            count += 1
            if wait { try await Task.sleep(for: .seconds(5)) }
            let path = connection.mountPath
            volumes[path] = .init(path: path, identity: UUID().uuidString)
            return [path]
        }
        func unmount(_ volume: VolumeReceipt) async throws { volumes[volume.path] = nil }
    }

    @Test func duplicateConnectCancelReopenAndReusedMountPath() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = Provider()
        func manager() -> NetworkMounts {
            NetworkMounts(directory: root, settings: settings, provider: provider, volumes: { provider.volumes })
        }
        let mounts = manager()
        let spec = try NetworkConnection(profile: settings.active.id, kind: .sftp, host: "dev").validated()
        try await mounts.save(spec, password: nil)
        provider.wait = true
        mounts.connect(spec)
        mounts.connect(spec)
        while provider.count == 0 { await Task.yield() }
        mounts.cancel(spec.id)
        while mounts.busy(spec.id) { await Task.yield() }
        #expect(provider.count == 1)
        #expect(mounts.volume(spec.id) == nil)
        provider.wait = false
        mounts.connect(spec)
        while mounts.busy(spec.id) { await Task.yield() }
        let reopened = manager()
        #expect(reopened.volume(spec.id) != nil)
        #expect(provider.count == 2)
        await #expect(throws: MountFailure.self) { try await reopened.remove(spec) }
        provider.volumes[spec.mountPath] = .init(path: spec.mountPath, identity: "another-device")
        reopened.refresh()
        #expect(reopened.volume(spec.id) == nil)
        #expect(throws: MountFailure.self) { try NetworkVolumes.check(URL(filePath: spec.mountPath + "/doc"), writing: true) }
        #expect(NetworkVolumes.known(URL(filePath: spec.mountPath + "-other/doc")) == nil)
        reopened.disconnect(spec)
        #expect(provider.volumes[spec.mountPath] != nil)
    }
}
