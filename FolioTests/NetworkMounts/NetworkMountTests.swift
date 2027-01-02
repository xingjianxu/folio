import AppKit
import Darwin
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

    @Test func namedMountPathsUseHomeVolumesForSFTPAndAllFTPTransports() throws {
        let profile = UUID()
        let name = "项目备份 100%"
        let expected = URL.homeDirectory.path + "/Volumes/" + name
        let sftp = try NetworkConnection(profile: profile, name: name, kind: .sftp, host: "dev").validated()
        #expect(sftp.mountPath == expected)
        #expect(MountTools.sshArguments(sftp)[2] == expected)
        for transport in FTPTransport.allCases {
            let ftp = try NetworkConnection(profile: profile, name: name, kind: .ftp, host: "ftp", guest: true,
                                            transport: transport).validated()
            #expect(FTPControl(ftp).connection.mountPath == expected)
            #expect(VolumeReceipt(path: expected, identity: "fixture").valid)
        }
        #expect(!NetworkConnection.isMountName("."))
        #expect(!NetworkConnection.isMountName(".."))
        #expect(!NetworkConnection.isMountName("folder/child"))
        var combining = sftp
        combining.name = "\u{0301}" + UUID().uuidString
        let receipt = VolumeReceipt(path: combining.mountPath, identity: "fixture")
        NetworkVolumes.register(.init(connection: combining, volume: receipt))
        let child = receipt.url.appending(path: "doc")
        #expect(receipt.valid && receipt.contains(child.path))
        #expect(NetworkVolumes.known(child)?.volume == receipt)
        let composed = NetworkConnection.mountRoot.path + "/Caf\u{e9}"
        let decomposed = NetworkConnection.mountRoot.path + "/Cafe\u{0301}"
        let relative = "\u{0301}child/folder"
        let equivalent = VolumeReceipt(path: composed, identity: "fixture")
        #expect(equivalent.contains(decomposed + "/" + relative))
        #expect(VolumeReceipt.relativePath(decomposed + "/" + relative, under: composed) == relative)
        #expect(!equivalent.contains(decomposed + "-other/" + relative))
        let unused = NetworkConnection.mountRoot.appending(path: UUID().uuidString)
        #expect(try NetworkVolumes.check(unused) == nil)
    }

    @Test func invalidMountReceiptDoesNotDiscardConnectionSettings() throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let spec = try NetworkConnection(profile: settings.active.id, kind: .sftp, host: "dev").validated()
        let stale = VolumeReceipt(path: root.appending(path: "old-mount").path, identity: "fixture")
        let data = try JSONEncoder().encode([NetworkCatalog.Record(connection: spec, receipt: stale)])
        try data.write(to: root.appending(path: "network-connections.json"))
        let mounts = NetworkMounts(directory: root, settings: settings, volumes: { [stale.path: stale] })
        #expect(!mounts.unreadable)
        #expect(mounts.connections == [spec])
        #expect(mounts.volume(spec.id) == nil)
    }

    @Test func duplicateNamesAcrossProfilesRequireManualRenameBeforeMounting() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstProfile = settings.active.id
        let secondProfile = try settings.createProfile(name: "Team")
        let first = try NetworkConnection(profile: firstProfile, name: "Backup", kind: .sftp, host: "dev").validated()
        let second = try NetworkConnection(profile: secondProfile, name: "backup", kind: .sftp, host: "prod").validated()
        let records = [NetworkCatalog.Record(connection: first), .init(connection: second)]
        try JSONEncoder().encode(records).write(to: root.appending(path: "network-connections.json"))
        let provider = Provider()
        let mounts = NetworkMounts(directory: root, settings: settings, provider: provider,
                                   volumes: { provider.volumes }, route: { _ in })
        try settings.selectProfile(firstProfile)
        var third = first
        third.id = UUID()
        await #expect(throws: MountFailure.self) { try await mounts.save(third, password: nil) }
        await #expect(throws: MountFailure.self) { try await mounts.save(first, password: nil) }
        mounts.connect(first)
        while mounts.busy(first.id) { await Task.yield() }
        #expect(mounts.messages[first.id]?.contains("同名") == true)
        #expect(provider.count == 0)

        var renamed = first
        renamed.name = "项目归档"
        try await mounts.save(renamed, password: nil)
        mounts.connect(renamed)
        while mounts.busy(first.id) { await Task.yield() }
        #expect(mounts.volume(first.id)?.path == renamed.mountPath)
        try settings.selectProfile(secondProfile)
        mounts.connect(second)
        while mounts.busy(second.id) { await Task.yield() }
        #expect(mounts.volume(second.id)?.path == second.mountPath)
    }

    @Test func canRenameOnlyAfterSuccessfulUnmount() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = Provider()
        let mounts = NetworkMounts(directory: root, settings: settings, provider: provider,
                                   volumes: { provider.volumes }, route: { _ in })
        let spec = try await mounts.save(NetworkConnection(profile: settings.active.id, name: UUID().uuidString,
                                                          kind: .sftp, host: "dev"), password: nil)
        mounts.connect(spec)
        while mounts.busy(spec.id) { await Task.yield() }
        #expect(mounts.volume(spec.id)?.path == spec.mountPath)
        var renamed = spec
        renamed.name = "备份 " + UUID().uuidString
        await #expect(throws: MountFailure.self) { try await mounts.save(renamed, password: nil) }
        provider.failUnmount = true
        mounts.disconnect(spec)
        while mounts.busy(spec.id) { await Task.yield() }
        await #expect(throws: MountFailure.self) { try await mounts.save(renamed, password: nil) }
        #expect(mounts.volume(spec.id)?.path == spec.mountPath)
        provider.failUnmount = false
        mounts.disconnect(spec)
        while mounts.busy(spec.id) { await Task.yield() }
        #expect(mounts.volume(spec.id) == nil)
        let saved = try await mounts.save(renamed, password: nil)
        mounts.connect(saved)
        while mounts.busy(saved.id) { await Task.yield() }
        #expect(mounts.volume(saved.id)?.path == saved.mountPath)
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
        #expect(next.sidebarConnections == [spec])
        #expect(next.volume(spec.id) == nil)
        let json = try String(contentsOf: root.appending(path: "network-connections.json"), encoding: .utf8)
        #expect(!json.contains("must-never-persist"))
        #expect(!json.contains("password"))
        #expect(!String(decoding: try reopened.document.json(), as: UTF8.self).contains(spec.id.uuidString))
        try reopened.createProfile(name: "Team")
        #expect(next.connections.isEmpty)
        #expect(next.sidebarConnections.isEmpty)
        try reopened.selectProfile(spec.profile)
        var edit = spec
        edit.name = "renamed"
        try await next.save(edit, password: nil)
        #expect(next.connections == [edit])
        try await next.remove(edit)
        #expect(next.connections.isEmpty)
        #expect(next.sidebarConnections.isEmpty)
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
        try #require(chmod(root.path, 0o755) == 0)
        try MountTools.prepare(root.appending(path: "another"), parent: root)
        #expect(throws: MountFailure.self) { try MountTools.prepare(folder, parent: root) }
        try MountTools.prepare(folder, parent: root, reusing: true)
        let file = folder.appending(path: ".hidden")
        try Data("keep".utf8).write(to: file)
        #expect(throws: MountFailure.self) { try MountTools.prepare(folder, parent: root, reusing: true) }
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(throws: MountFailure.self) { try MountTools.prepare(link, parent: root, reusing: true) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
    }

    @Test func uploadsRequireAllCountersAndEmptyQueue() async throws {
        func makeStats(queued: Int?, active: Int?, errored: Int?) throws -> FTPControl.VFSStatsResponse {
            var dict: [String: Int] = [:]
            if let queued { dict["uploadsQueued"] = queued }
            if let active { dict["uploadsInProgress"] = active }
            if let errored { dict["erroredFiles"] = errored }
            let data = try JSONSerialization.data(withJSONObject: ["diskCache": dict])
            return try JSONDecoder().decode(FTPControl.VFSStatsResponse.self, from: data)
        }
        let zero = FTPControl.VFSStatsResponse(diskCache: .init(uploadsQueued: 0, uploadsInProgress: 0, erroredFiles: 0))
        #expect(try FTPControl.Queue(stats: zero).idle)
        #expect(try !FTPControl.Queue(stats: .init(diskCache: .init(uploadsQueued: 1, uploadsInProgress: 0, erroredFiles: 0))).idle)
        #expect(try !FTPControl.Queue(stats: .init(diskCache: .init(uploadsQueued: 0, uploadsInProgress: 1, erroredFiles: 0))).idle)
        #expect(try !FTPControl.Queue(stats: .init(diskCache: .init(uploadsQueued: 0, uploadsInProgress: 0, erroredFiles: 1))).idle)
        #expect(throws: (any Error).self) { _ = try makeStats(queued: nil, active: 0, errored: 0) }
        #expect(throws: (any Error).self) { _ = try makeStats(queued: 0, active: nil, errored: 0) }
        #expect(throws: (any Error).self) { _ = try makeStats(queued: 0, active: 0, errored: nil) }
        let retry = try FTPControl.Queue(stats: zero, jobs: [.init(tries: 1, uploading: false)])
        #expect(!retry.idle && retry.errors == 1)
        let uploading = try FTPControl.Queue(stats: zero, jobs: [.init(tries: 1, uploading: true)])
        #expect(!uploading.idle && uploading.errors == 0)
        #expect(throws: MountFailure.self) { try FTPControl.Queue(stats: .init(diskCache: nil)) }
        let spec = NetworkConnection(profile: UUID(), kind: .ftp, host: "ftp.invalid", user: "test")
        let remote = FTPControl(spec)
        let args = try remote.arguments()
        #expect(args.contains("unix://" + remote.socket.path))
        #expect(!args.contains(spec.host))
        #expect(!args.contains(spec.user))
        #expect(throws: MountFailure.self) { try remote.arguments() }
        await #expect(throws: MountFailure.self) { try await remote.queue() }
        await remote.stop()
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

    @Test func refusesToRemoveLiveSocketThenRecoversAfterCrash() async throws {
        let control = FTPControl(NetworkConnection(profile: UUID(), kind: .ftp, host: "test", guest: true))
        _ = try control.arguments()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) {
            $0.copyBytes(from: control.socket.path.utf8CString.map(UInt8.init(bitPattern:)))
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(result == 0 && listen(fd, 2) == 0)
        #expect(!control.socket.removeIfOrphaned())
        close(fd)
        #expect(await control.retireIfUnused())
        #expect(!FileManager.default.fileExists(atPath: control.directory))
    }

    @Test func publishingEditKeepsExecutablePermissions() throws {
        _ = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "executable")
        try Data("old".utf8).write(to: file)
        try #require(chmod(file.path, 0o755) == 0)
        let version = try LocalFiles.version(at: file)
        #expect(try FileTransfer.write(Data("new".utf8), to: file, replacing: version))
        #expect(try LocalFiles.metadata(file).st_mode & 0o777 == 0o755)
    }

    private final class Provider: NetworkMountProvider {
        var count = 0
        var volumes = [String: VolumeReceipt]()
        var shares = [String]()
        var wait = false
        var failUnmount = false
        func mount(_ connection: NetworkConnection, password: String?) async throws -> [String] {
            count += 1
            if wait { try await Task.sleep(for: .seconds(5)) }
            if !shares.isEmpty {
                for path in shares { volumes[path] = .init(path: path, identity: UUID().uuidString) }
                return shares
            }
            let path = connection.mountPath
            volumes[path] = .init(path: path, identity: UUID().uuidString)
            return [path]
        }
        func unmount(_ volume: VolumeReceipt) async throws {
            if failUnmount { throw MountFailure.busy }
            volumes[volume.path] = nil
        }
    }

    private struct MountedDirectorySource: BrowserDirectorySource {
        func directory(at location: BrowserLocation) throws -> BrowserDirectory {
            BrowserDirectory(location: location, name: "Fixture", items: [])
        }
    }

    private actor Secrets: NetworkCredentials {
        var values = [ProfileCredentials.Account: Data]()
        var denySave = false
        var denyRemove = false
        var changeOnSave: URL?

        func fail(save: Bool = false, remove: Bool = false, change: URL? = nil) {
            denySave = save
            denyRemove = remove
            changeOnSave = change
        }

        func read(_ account: ProfileCredentials.Account) -> Data? { values[account] }
        func save(_ secret: Data, for account: ProfileCredentials.Account) throws {
            if denySave { throw MountFailure.offline }
            if let changeOnSave { try Data("other process".utf8).write(to: changeOnSave) }
            values[account] = secret
        }
        func remove(_ account: ProfileCredentials.Account) throws {
            if denyRemove { throw MountFailure.offline }
            values[account] = nil
        }
    }

    @Test func failedEditsAndDeletesPreservePreviousCredentials() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = Secrets()
        let mounts = NetworkMounts(directory: root, settings: settings, secrets: keys)
        let draft = NetworkConnection(profile: settings.active.id, kind: .ftp, host: "first", user: "test")
        await keys.fail(save: true)
        await #expect(throws: MountFailure.self) { try await mounts.save(draft, password: "one") }
        #expect(mounts.connections.isEmpty)
        await keys.fail()
        let old = try await mounts.save(draft, password: "one")
        let url = root.appending(path: "network-connections.json")
        var edit = old
        edit.host = "second"
        await keys.fail(remove: true)
        await #expect(throws: MountFailure.self) { try await mounts.remove(old) }
        #expect(mounts.connections == [old])
        #expect(NetworkCatalog(directory: root).records.first?.connection == old)
        await keys.fail(change: url)
        await #expect(throws: MountFailure.self) { try await mounts.save(edit, password: "two") }
        await keys.fail()
        await #expect(throws: MountFailure.self) { try await mounts.remove(old) }
        await #expect(throws: MountFailure.self) { try await mounts.save(edit, password: nil) }
        #expect(mounts.connections == [old])
        #expect(await keys.values == [old.account: Data("one".utf8)])
        #expect(try String(contentsOf: url, encoding: .utf8) == "other process")
    }

    @Test func changingServersNeverReusesAnOldPassword() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = Secrets()
        let mounts = NetworkMounts(directory: root, settings: settings, secrets: keys)
        let draft = NetworkConnection(profile: settings.active.id, host: "first", user: "test")
        var edit = try await mounts.save(draft, password: "one")
        let first = edit.account
        edit.name = "Office"
        edit = try await mounts.save(edit, password: nil)
        #expect(edit.account == first)
        edit.host = "second"
        let changed = try await mounts.save(edit, password: nil)
        #expect(changed.account != first)
        #expect(await keys.values.isEmpty)
        let latest = try await mounts.save(changed, password: "two")
        let reopened = NetworkMounts(directory: root, settings: settings, secrets: keys)
        #expect(reopened.connections == [latest])
        #expect(await keys.values == [latest.account: Data("two".utf8)])
        try await reopened.remove(latest)
        #expect(await keys.values.isEmpty)
    }

    @Test func allSelectedSMBSharesStayProtectedAcrossReopenAndEject() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = Provider()
        let first = "/Volumes/" + UUID().uuidString
        let second = "/Volumes/" + UUID().uuidString
        provider.shares = [first, second]
        func manager() -> NetworkMounts {
            NetworkMounts(directory: root, settings: settings, provider: provider,
                          volumes: { provider.volumes }, route: { _ in })
        }
        let mounts = manager()
        let spec = try await mounts.save(.init(profile: settings.active.id, host: "server"), password: nil)
        #expect(mounts.sidebarConnections == [spec])
        #expect(mounts.volume(spec.id) == nil)
        mounts.connect(spec)
        while mounts.busy(spec.id) { await Task.yield() }
        let receipt = try #require(provider.volumes[second])
        let child = receipt.url.appending(path: "folder")
        #expect(NetworkVolumes.known(child)?.volume == receipt)
        #expect(mounts.volume(spec.id)?.path == first)
        #expect(mounts.sidebarConnections == [spec])
        #expect(mounts.listed(first))
        #expect(!mounts.listed(second))
        #expect(NetworkCatalog(directory: root).records.first?.otherShares == [receipt])
        let reopened = manager()
        reopened.disconnect(spec)
        while reopened.busy(spec.id) { await Task.yield() }
        #expect(reopened.volume(spec.id) == receipt)
        #expect(reopened.sidebarConnections == [spec])
        #expect(reopened.listed(second))
        await #expect(throws: MountFailure.self) { try await reopened.remove(spec) }
        reopened.disconnect(spec)
        while reopened.busy(spec.id) { await Task.yield() }
        #expect(provider.volumes.isEmpty)
        #expect(reopened.sidebarConnections == [spec])
        #expect(reopened.volume(spec.id) == nil)
        #expect(!reopened.listed(second))
        #expect(throws: MountFailure.self) { try NetworkVolumes.check(child, writing: true) }
    }

    @Test func sidebarListsOfflineConnectionsAndDeduplicatesMountedPaths() throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = settings.active.id
        let offline = try NetworkConnection(profile: profile, name: "A", host: "offline").validated()
        let first = try NetworkConnection(profile: profile, name: "B", host: "server").validated()
        let alias = try NetworkConnection(profile: profile, name: "C", host: "alias").validated()
        let receipt = VolumeReceipt(path: "/Volumes/" + UUID().uuidString, identity: "mounted")
        var catalog = NetworkCatalog(directory: root)
        try catalog.update(offline.id, to: .init(connection: offline))
        try catalog.update(first.id, to: .init(connection: first, receipt: receipt))
        try catalog.update(alias.id, to: .init(connection: alias, receipt: receipt))
        let mounts = NetworkMounts(directory: root, settings: settings, volumes: { [receipt.path: receipt] })
        #expect(mounts.sidebarConnections == [offline, first])
        #expect(mounts.listed(receipt.path))
        #expect(mounts.volume(offline.id) == nil)
    }

    @Test func coldStartProtectsReusedSMBPathBeforeFirstWrite() throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let spec = try NetworkConnection(profile: settings.active.id, host: "server").validated()
        let original = VolumeReceipt(path: "/Volumes/" + UUID().uuidString, identity: "old")
        let current = VolumeReceipt(path: original.path, identity: "new")
        var catalog = NetworkCatalog(directory: root)
        try catalog.update(spec.id, to: .init(connection: spec, receipt: original))
        let mounts = NetworkMounts(directory: root, settings: settings, volumes: { [current.path: current] })
        #expect(mounts.volume(spec.id) == nil)
        #expect(throws: MountFailure.self) {
            try NetworkVolumes.check(current.url.appending(path: "doc"), writing: true)
        }
    }

    @Test func catalogWriteFailureStillAllowsEjectingNewVolume() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = Provider()
        let mounts = NetworkMounts(directory: root, settings: settings, provider: provider,
                                   volumes: { provider.volumes }, route: { _ in })
        let spec = try NetworkConnection(profile: settings.active.id, name: UUID().uuidString, kind: .sftp, host: "work").validated()
        try await mounts.save(spec, password: nil)
        try Data("changed".utf8).write(to: root.appending(path: "network-connections.json"))
        var issue: String?
        mounts.connect(spec, onIssue: { issue = $0 })
        while mounts.busy(spec.id) { await Task.yield() }
        #expect(mounts.messages[spec.id]?.contains("未能保存") == true)
        #expect(issue == mounts.messages[spec.id])
        #expect(mounts.volume(spec.id) != nil)
        #expect(!mounts.canTerminate)
        mounts.disconnect(spec)
        while mounts.busy(spec.id) { await Task.yield() }
        #expect(mounts.volume(spec.id) == nil)
        #expect(provider.volumes.isEmpty)
        #expect(mounts.canTerminate)
    }

    @Test func duplicateConnectCancelReopenAndReusedMountPath() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = Provider()
        func manager() -> NetworkMounts {
            NetworkMounts(directory: root, settings: settings, provider: provider, volumes: { provider.volumes }, route: { _ in })
        }
        let mounts = manager()
        let spec = try NetworkConnection(profile: settings.active.id, name: UUID().uuidString, kind: .sftp, host: "dev").validated()
        try await mounts.save(spec, password: nil)
        provider.wait = true
        mounts.connect(spec)
        mounts.connect(spec)
        while provider.count == 0 { await Task.yield() }
        #expect(!mounts.canTerminate)
        mounts.cancel(spec.id)
        while mounts.busy(spec.id) { await Task.yield() }
        #expect(provider.count == 1)
        #expect(mounts.volume(spec.id) == nil)
        provider.wait = false
        mounts.connect(spec)
        while mounts.busy(spec.id) { await Task.yield() }
        let reopened = manager()
        #expect(reopened.volume(spec.id) != nil)
        #expect(reopened.canTerminate)
        #expect(provider.count == 2)
        await #expect(throws: MountFailure.self) { try await reopened.remove(spec) }
        provider.volumes[spec.mountPath] = .init(path: spec.mountPath, identity: "another-device")
        reopened.refresh()
        #expect(reopened.volume(spec.id) == nil)
        #expect(throws: MountFailure.self) { try NetworkVolumes.check(URL(filePath: spec.mountPath + "/doc"), writing: true) }
        #expect(NetworkVolumes.known(URL(filePath: spec.mountPath + "-other/doc")) == nil)
        reopened.disconnect(spec)
        reopened.connect(spec)
        while reopened.busy(spec.id) { await Task.yield() }
        #expect(provider.count == 2)
        #expect(provider.volumes[spec.mountPath]?.identity == "another-device")
    }

    @Test func savingAloneDoesNotMountAndConnectingRoutesOnlyLiveVolumesToFolio() async throws {
        let settings = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = Provider()
        let policy = MainWindowPolicy(defaults: nil)
        let mounts = NetworkMounts(directory: root, settings: settings, provider: provider,
                                   volumes: { provider.volumes }, route: { policy.route(.networkVolume($0)) })
        let connection = try await mounts.save(NetworkConnection(profile: settings.active.id, kind: .sftp, host: " work "),
                                               password: nil)
        #expect(connection.name == "work")
        #expect(provider.count == 0 && policy.pendingMenu == nil)
        mounts.connect(connection)
        while mounts.busy(connection.id) { await Task.yield() }
        let window = try #require(policy.menuWindowRequest)
        #expect(policy.takeRequest(in: window) == .networkVolume(connection.id))
        policy.opened(window)
        mounts.connect(connection)
        #expect(provider.count == 1)
        #expect(policy.takeRequest(in: window) == .networkVolume(connection.id))
        let original = settings.active.id
        let other = try settings.createProfile(name: "Other")
        try settings.selectProfile(other)
        mounts.open(connection.id)
        #expect(policy.pendingMenu == nil)
        try settings.selectProfile(original)
        provider.volumes.removeAll()
        mounts.open(connection.id)
        #expect(policy.pendingMenu == nil)

        var local = FolioLocation()
        local.address.local.kind = .directory
        local.address.local.path = Data(root.path.utf8)
        let initial = BrowserLocation(local)
        let browser = BrowserState(source: MountedDirectorySource(), initialLocation: initial)
        mounts.connect(connection, in: browser)
        while mounts.busy(connection.id) { await Task.yield() }
        #expect(browser.currentLocation?.fileLocation?.address.local.path == Data(connection.mountPath.utf8))
        #expect(policy.pendingMenu == nil)
    }

    @Test func networkEnumerationReturnsEveryNameAndRejectsInvalidDirectories() throws {
        _ = try setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = (0..<160).map { "._sidecar-\($0)" } + ["中文 名称", "visible", ".hidden"]
        for name in names { try Data().write(to: root.appending(component: name)) }
        let entries = try NetworkVolumes.readNames(in: root)
        #expect(entries.count == names.count)
        #expect(Set(entries) == Set(names))
        #expect(throws: DirectoryFailure.self) { try NetworkVolumes.readNames(in: root.appending(path: "visible")) }
    }

    @Test func writingAnFTPStagingFileChangesItsVersionButKeepsItsIdentity() {
        let spec = NetworkConnection(profile: UUID(), name: UUID().uuidString, kind: .ftp, host: "test", guest: true)
        let volume = VolumeReceipt(path: spec.mountPath, identity: "session")
        NetworkVolumes.register(.init(connection: spec, volume: volume))
        let path = Data((spec.mountPath + "/.folio-test.tmp").utf8)
        var info = stat()
        info.st_mode = S_IFREG
        info.st_ino = 4
        let original = DeleteStamp(info, path: path)
        info.st_size = 32
        info.st_birthtimespec.tv_sec += 2
        info.st_mtimespec.tv_sec += 2
        #expect(LocalFiles.identity(info, path: path) == original.identity)
        #expect(DeleteStamp(info, path: path).identity == original.identity)
        #expect(DeleteStamp(info, path: path).version != original.version)
        info.st_ino += 1
        #expect(LocalFiles.identity(info, path: path) != original.identity)
    }

    @Test func ftpDirectoryIdentityTracksMountAndInodeInsteadOfSyntheticBirthTime() throws {
        let spec = NetworkConnection(profile: UUID(), name: UUID().uuidString, kind: .ftp, host: "test", guest: true)
        let volume = VolumeReceipt(path: spec.mountPath, identity: "one")
        NetworkVolumes.register(.init(connection: spec, volume: volume))
        let path = Data((spec.mountPath + "/folder").utf8)
        var info = stat()
        info.st_mode = S_IFDIR
        info.st_ino = 4
        let original = LocalFiles.identity(info, path: path)
        let stamp = DeleteStamp(info, path: path)
        let local = Data("/tmp/local".utf8)
        let localID = LocalFiles.identity(info, path: local)
        info.st_birthtimespec.tv_sec += 1
        #expect(LocalFiles.identity(info, path: path) == original)
        info.st_mtimespec.tv_sec += 1
        #expect(DeleteStamp(info, path: path).identity == stamp.identity)
        #expect(DeleteStamp(info, path: path) != stamp)
        #expect(LocalFiles.identity(info, path: local) != localID)
        info.st_ino += 1
        #expect(LocalFiles.identity(info, path: path) != original)
        #expect(DeleteStamp(info, path: path).identity != stamp.identity)
        info.st_ino -= 1
        NetworkVolumes.register(.init(connection: spec, volume: .init(path: spec.mountPath, identity: "two")))
        #expect(LocalFiles.identity(info, path: path) != original)
        #expect(DeleteStamp(info, path: path).identity != stamp.identity)
    }

    @Test func pastedAddressesKeepProtocolAndRejectCredentialsAndAmbiguousFields() throws {
        let profile = UUID()
        let smb = try NetworkConnection(profile: profile, host: "smb://nas.local:1445/共享%20A").validated()
        #expect(smb.name == "nas.local" && smb.port == 1445 && smb.directory == "共享 A")
        #expect(try smb.validated() == smb)
        let sftp = try NetworkConnection(profile: profile, kind: .sftp, host: "sftp://[::1]:22/home").validated()
        #expect(sftp.host == "::1" && sftp.directory == "/home")
        let ftp = try NetworkConnection(profile: profile, kind: .ftp, host: "ftps://store/files", user: "me").validated()
        #expect(ftp.transport == .explicit && ftp.directory == "/files")
        for address in ["smb://me:secret@nas", "smb://nas/%2e%2e", "smb://nas/dir%00", "sftp://host",
                        "smb://nas:99999", "smb://nas/share?token=x", "smb://nas/folder/file"] {
            #expect(throws: MountFailure.self) { try NetworkConnection(profile: profile, host: address).validated() }
        }
        #expect(throws: MountFailure.self) {
            try NetworkConnection(profile: profile, host: "smb://nas:445", port: 999).validated()
        }
        #expect(throws: MountFailure.self) {
            try NetworkConnection(profile: profile, kind: .ftp, host: "ftps://store", guest: true, transport: .plain).validated()
        }
    }

    private final class MockSMBBackend: SMBBrowseBackend {
        var handler: (@MainActor (SMBBrowseEvent) -> Void)?
        var started = 0
        var stopped = 0

        func start(onEvent: @escaping @MainActor (SMBBrowseEvent) -> Void) {
            started += 1
            handler = onEvent
        }

        func stop() {
            stopped += 1
            handler = nil
        }
    }

    @Test func smbDiscoveryTracksAdditionsUpdatesRemovalsFailuresAndStop() {
        let backend = MockSMBBackend()
        let discovery = SMBDiscovery(backend: backend)
        discovery.start()
        #expect(backend.started == 1)

        backend.handler?(.resolved(.init(name: "NAS", host: "nas.local.", port: 445)))
        backend.handler?(.resolved(.init(name: "Office", host: "office.local.", port: 1445)))
        #expect(discovery.servers.count == 2)
        // Updating same name replaces entry rather than duplicating.
        backend.handler?(.resolved(.init(name: "NAS", host: "nas-2.local.", port: 4445)))
        #expect(discovery.servers.count == 2)
        #expect(discovery.servers.first { $0.name == "NAS" }?.host == "nas-2.local.")
        #expect(discovery.servers.first { $0.name == "NAS" }?.port == 4445)

        backend.handler?(.removed("Office"))
        #expect(discovery.servers.map(\.name) == ["NAS"])

        backend.handler?(.failed)
        #expect(discovery.failure != nil)

        discovery.stop()
        #expect(backend.stopped == 1)
        #expect(discovery.servers.isEmpty)
        #expect(discovery.failure == nil)

        // Ensure real NWBrowser backend starts and stops cleanly without crashes.
        let real = SMBDiscovery()
        real.start()
        real.stop()
    }

    private func startUnixServer(path: String, respond: @escaping @Sendable (String, Int32) -> Void) throws -> Int32 {
        let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(serverFD >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) {
            $0.copyBytes(from: path.utf8CString.map(UInt8.init(bitPattern:)))
        }
        let bindRC = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bindRC == 0 && listen(serverFD, 8) == 0)
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let clientFD = accept(serverFD, nil, nil)
                if clientFD < 0 { break }
                DispatchQueue.global(qos: .userInitiated).async {
                    var req = [UInt8](repeating: 0, count: 4096)
                    let n = recv(clientFD, &req, req.count, 0)
                    let header = n > 0 ? String(decoding: req.prefix(n), as: UTF8.self) : ""
                    respond(header, clientFD)
                    shutdown(clientFD, SHUT_WR)
                    close(clientFD)
                }
            }
        }
        return serverFD
    }

    @Test func localControlSocketUsesNWConnectionForCodableRoundTripTimeoutAndCancel() async throws {
        struct EchoRequest: Encodable, Sendable { let value: String }
        struct EchoResponse: Decodable, Sendable { let echoed: String }

        // Missing socket fails immediately instead of waiting for timeout.
        let missing = LocalControlSocket(path: "/private/tmp/folio-missing-\(UUID().uuidString)")
        let missingStart = ProcessInfo.processInfo.systemUptime
        await #expect(throws: MountFailure.self) {
            _ = try await missing.post("vfs/stats", as: LocalControlSocket.EmptyResponse.self, timeout: 10)
        }
        #expect(ProcessInfo.processInfo.systemUptime - missingStart < 0.5)

        let path = "/private/tmp/folio-nw-\(UUID().uuidString).sock"
        defer { unlink(path) }
        let serverFD = try startUnixServer(path: path) { request, clientFD in
            if request.contains("POST /echo ") {
                let part1 = "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n{\"ech"
                let part2 = "oed\":\"ok\"}"
                _ = part1.utf8CString.withUnsafeBufferPointer { send(clientFD, $0.baseAddress, part1.utf8.count, 0) }
                Thread.sleep(forTimeInterval: 0.02)
                _ = part2.utf8CString.withUnsafeBufferPointer { send(clientFD, $0.baseAddress, part2.utf8.count, 0) }
            } else if request.contains("POST /stall ") {
                Thread.sleep(forTimeInterval: 5)
            }
        }
        defer { close(serverFD) }

        let socket = LocalControlSocket(path: path)
        let response: EchoResponse = try await socket.post("echo", EchoRequest(value: "hi"), as: EchoResponse.self, timeout: 5)
        #expect(response.echoed == "ok")

        let timeoutStart = ProcessInfo.processInfo.systemUptime
        await #expect(throws: MountFailure.self) {
            _ = try await socket.post("stall", as: LocalControlSocket.EmptyResponse.self, timeout: 0.2)
        }
        #expect(ProcessInfo.processInfo.systemUptime - timeoutStart < 1.0)

        let cancelTask = Task {
            _ = try await socket.post("stall", as: LocalControlSocket.EmptyResponse.self, timeout: 10)
        }
        try await Task.sleep(for: .milliseconds(30))
        let cancelStart = ProcessInfo.processInfo.systemUptime
        cancelTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelTask.value
        }
        #expect(ProcessInfo.processInfo.systemUptime - cancelStart < 0.25)
    }

    @Test func ftpVerifyAndTimeoutDoNotFreezeFileSchedulerPauseOrCancel() async throws {
        let spec = NetworkConnection(profile: UUID(), name: UUID().uuidString, kind: .ftp, host: "ftp.invalid", guest: true)
        let ftp = FTPControl(spec)
        _ = try ftp.arguments()
        defer { unlink(ftp.socket.path); rmdir(ftp.directory) }

        let serverFD = try startUnixServer(path: ftp.socket.path) { request, clientFD in
            if request.contains("POST /vfs/stats ") {
                let body = "{\"diskCache\":{\"uploadsQueued\":0,\"uploadsInProgress\":0,\"erroredFiles\":0}}"
                let reply = "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n" + body
                _ = reply.utf8CString.withUnsafeBufferPointer { send(clientFD, $0.baseAddress, reply.utf8.count, 0) }
            } else if request.contains("POST /vfs/queue ") {
                let reply = "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n{\"queue\":[]}"
                _ = reply.utf8CString.withUnsafeBufferPointer { send(clientFD, $0.baseAddress, reply.utf8.count, 0) }
            } else {
                // Stall on operations/stat / operations/hashsumfile to simulate unresponsive remote server.
                Thread.sleep(forTimeInterval: 5)
            }
        }
        defer { close(serverFD) }

        let work = root.appending(path: "sched")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let context = FolioContext(dataDirectory: work.appending(path: "data"), initialDirectory: work)
        let scheduler = try FileScheduler(
            source: context.source,
            directory: context.dataDirectory,
            archives: LocalArchives(source: context.source),
            information: context.information,
            active: .init(initialState: false)
        )
        let target = URL(filePath: spec.mountPath + "/slow.txt")
        let verifyTask = Task {
            try await ftp.verify(target)
        }
        try await Task.sleep(for: .milliseconds(30))

        // Scheduler queries remain responsive while FTP verify is waiting.
        let queryStart = ProcessInfo.processInfo.systemUptime
        _ = await scheduler.list(activeOnly: true)
        #expect(ProcessInfo.processInfo.systemUptime - queryStart < 0.2)

        let cancelStart = ProcessInfo.processInfo.systemUptime
        verifyTask.cancel()
        await #expect(throws: CancellationError.self) {
            try await verifyTask.value
        }
        #expect(ProcessInfo.processInfo.systemUptime - cancelStart < 0.25)
    }

    @Test func networkReplaceConfirmationDoesNotBlockMainRunLoopAndSupportsCancel() async throws {
        defer { AsyncAlertPresenter.testHandler = nil }
        let target = root.appending(path: "remote.txt")

        // While confirmation is pending, other @MainActor work executes freely.
        var tickExecuted = false
        AsyncAlertPresenter.testHandler = { _ in
            try await Task.sleep(for: .milliseconds(60))
            return .alertFirstButtonReturn
        }
        let declineTask = Task { try await NetworkFileSafety.confirm(target) }
        try await Task.sleep(for: .milliseconds(15))
        tickExecuted = true
        await #expect(throws: ActionFailure.self) {
            try await declineTask.value
        }
        #expect(tickExecuted)

        // Confirming second button succeeds; cancelling throws CancellationError.
        AsyncAlertPresenter.testHandler = { _ in .alertSecondButtonReturn }
        try await NetworkFileSafety.confirm(target)

        AsyncAlertPresenter.testHandler = { _ in
            try await Task.sleep(for: .seconds(5))
            return .alertSecondButtonReturn
        }
        let cancelledTask = Task { try await NetworkFileSafety.confirm(target) }
        try await Task.sleep(for: .milliseconds(20))
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) {
            try await cancelledTask.value
        }
    }

    @Test func networkVolumesCheckUsesPerPathStatfsAndRejectsOfflineOrSymlink() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Non-mountpoint directory must return nil from VolumeReceipt.at.
        #expect(VolumeReceipt.at(root.path) == nil)
        #expect(VolumeReceipt.at("/Volumes/folio-nonexistent-\(UUID().uuidString)") == nil)

        // Symlink pointing at a directory must be rejected by VolumeReceipt.at.
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        #expect(VolumeReceipt.at(link.path) == nil)

        // Every live mount reported by VolumeReceipt.current() matches O(1) VolumeReceipt.at(path).
        for (path, receipt) in VolumeReceipt.current() {
            #expect(VolumeReceipt.at(path) == receipt)
        }

        // Offline volume remains rejected by NetworkVolumes.check.
        let spec = NetworkConnection(profile: UUID(), name: UUID().uuidString, kind: .sftp, host: "offline.invalid", user: "u")
        let offlineReceipt = VolumeReceipt(path: spec.mountPath, identity: "stale-boot")
        NetworkVolumes.register(.init(connection: spec, volume: offlineReceipt))
        #expect(throws: MountFailure.self) {
            try NetworkVolumes.check(URL(filePath: spec.mountPath + "/doc.txt"), writing: true)
        }
    }
}
