import CryptoKit
import Darwin
import Foundation

enum CommandLineInstaller {
    private struct Receipt: Codable, Equatable {
        let size: Int
        let digest: String
        let version: String

        // The original install-local.sh copied the script from #107 without a receipt.
        static let legacy = Receipt(size: 1060, digest: "EeN25Cjet9QoRJK6dGVi6dy/e1qHYmeTGKyuk+r6gKE=", version: "legacy")
    }

    private static let attribute = "cn.bixlab.Folio.command"

    static func checkAtLaunch() {
        let app = Bundle.main
        let home = URL.homeDirectory
        // The command always opens this copy, never a development or test build.
        guard !FolioConfiguration.isTesting, app.bundleIdentifier == "cn.bixlab.Folio.Local",
              app.bundleURL.path == home.appending(path: "Applications/Folio.app").path,
              let script = app.url(forResource: "folio", withExtension: "sh"),
              let version = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = app.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }

        Task.detached(priority: .utility) {
            do {
                // Finder's PATH often omits Homebrew.
                let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
                let directories = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
                try installIfNeeded(script: Data(contentsOf: script), version: "\(version) (\(build))",
                                    home: home, searchDirectories: directories)
            } catch {
                NSLog("无法安装 folio 命令：%@", error.localizedDescription)
            }
        }
    }

    static func installIfNeeded(script: Data, version: String, home: URL, searchDirectories: [String]) throws {
        let local = home.appending(component: ".local", directoryHint: .isDirectory)
        let bin = local.appending(component: "bin", directoryHint: .isDirectory)
        for directory in [local, bin] {
            if mkdir(directory.path, 0o755) != 0, errno != EEXIST { throw LocalFiles.error() }
            guard try LocalFiles.metadata(directory).st_mode & S_IFMT == S_IFDIR else { return }
        }

        let target = bin.appending(component: "folio", directoryHint: .notDirectory)
        let digest = Data(SHA256.hash(data: script)).base64EncodedString()
        let receipt = Receipt(size: script.count, digest: digest, version: version)
        var expected: String?
        var info = stat()
        if lstat(target.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid() else { return }
            let previous = try readReceipt(target)
            guard previous.size == info.st_size,
                  try FileTransfer.digest(target, length: UInt64(info.st_size)).base64EncodedString() == previous.digest
            else { return }
            if previous == receipt, info.st_mode & 0o100 != 0 { return }
            expected = LocalFiles.version(info)
        } else {
            guard errno == ENOENT else { throw LocalFiles.error() }
            // Avoid shadowing another installation when ~/.local/bin comes first.
            guard !searchDirectories.contains(where: {
                FileManager.default.isExecutableFile(atPath: URL(filePath: $0).appending(component: "folio").path)
            }) else { return }
        }

        // Publish the executable and its receipt together. A concurrent replacement
        // must still match the file we checked above.
        let temporary = FileTransfer.staging(at: target)
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LocalFiles.error() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var staged = try FileTransfer.StagingEntry(temporary, handle: file)
        defer { staged.cleanUp() }
        try file.write(contentsOf: script)
        let encoded = try JSONEncoder().encode(receipt)
        let result = encoded.withUnsafeBytes { fsetxattr(fd, attribute, $0.baseAddress, $0.count, 0, 0) }
        guard result == 0, fchmod(fd, 0o755) == 0 else { throw LocalFiles.error() }
        try staged.detach()
        try file.close()
        try FileTransfer.publish(temporary, to: target, replacing: expected)
    }

    private static func readReceipt(_ target: URL) throws -> Receipt {
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = getxattr(target.path, attribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        if count < 0 {
            guard errno == ENOATTR else { throw LocalFiles.error() }
            return .legacy
        }
        return try JSONDecoder().decode(Receipt.self, from: Data(bytes.prefix(count)))
    }
}
