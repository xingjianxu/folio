import Foundation
import Testing
@testable import Folio

@Suite(.timeLimit(.minutes(1)))
struct ArchiveCodingTests {
    @Test(arguments: ["zip", "tar", "tar.gz", "tar.bz2", "tar.xz", "tar.zst", "7z", "rar", "rar5"])
    func supportedFormatsReadBinaryData(_ format: String) throws {
        let fixture = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "ArchiveFixtures/sample." + format)
        let reader = try ArchiveReader(fixture)
        let bytes = try reader.read("sub/data.bin", limit: 1024)
        #expect(bytes == Data("Folio\0sample\n".utf8))
        if format.hasPrefix("tar.") {
            let metadata = try ArchiveReader(fixture)
            while let entry = try metadata.next() {
                #expect(entry.packed == nil)
            }
        }
    }

    @Test(arguments: ArchiveFormat.allCases)
    func createAndReadFormats(_ format: ArchiveFormat) throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "资料")
        try FileManager.default.createDirectory(at: folder.appending(path: "空目录"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("中文文件\0内容".utf8)
        try data.write(to: folder.appending(path: "报告.txt"))
        let second = root.appending(path: "表格.csv")
        try data.write(to: second)
        for method in format.methods.isEmpty ? [""] : format.methods {
            let url = root.appending(path: method + "output." + format.rawValue)
            var options = FolioArchiveOptions()
            options.format = format
            options.method = method.isEmpty ? nil : method
            let writer = try ArchiveWriter(url, options: options, password: "")
            try writer.append(folder, path: "资料")
            try writer.append(second, path: "表格.csv")
            try writer.closeAndVerify(url, password: "")
            if format == .zip {
                // The first entry has a Chinese name. Both headers must signal
                // UTF-8 to Windows readers, regardless of the selected method.
                let bytes = try Data(contentsOf: url)
                let central = try #require(bytes.range(of: Data([80, 75, 1, 2])))
                #expect(bytes[7] & 8 != 0)
                #expect(bytes[central.lowerBound + 9] & 8 != 0)
            }
            let reader = try ArchiveReader(url)
            #expect(reader.format == (format.supportsEncryption ? format.title : "TAR"))
            #expect(try reader.read("资料/报告.txt", limit: 128) == data)
            #expect(try ArchiveReader(url).read("表格.csv", limit: 128) == data)
        }
    }

    @Test func linkIsUnreadableWhileSafeSiblingCanBeRead() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "ArchiveFixtures/links.zip")
        let reader = try ArchiveReader(url)
        let link = try #require(try reader.next())
        #expect(link.path == "link" && !link.readable)
        #expect(throws: ActionFailure.self) { try reader.stream(link) { _ in } }
        #expect(try reader.read("safe.txt", limit: 16) == Data("safe".utf8))
    }

    @Test func rejectsTraversalAndTruncatedZIP() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "ArchiveFixtures")
        #expect(throws: ActionFailure.self) { try ArchiveReader(root.appending(path: "parent.zip")).next() }
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(contentsOf: root.appending(path: "gbk.zip")).prefix(48).write(to: url)
        #expect(throws: ActionFailure.self) { try ArchiveReader(url).next() }
    }

    @Test(arguments: [ArchiveFormat.zip, .seven])
    func encryptedArchiveIncludesEmptyFiles(_ format: ArchiveFormat) throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "secure." + format.rawValue)
        let empty = root.appending(path: "empty.txt")
        let data = root.appending(path: "data.txt")
        try Data().write(to: empty)
        try Data("hello".utf8).write(to: data)
        var options = FolioArchiveOptions()
        options.format = format
        options.encrypted = true
        options.hideNames = format == .seven
        let password = UUID().uuidString
        let writer = try ArchiveWriter(url, options: options, password: password)
        try writer.append(empty, path: "empty.txt")
        try writer.append(data, path: "data.txt")
        try writer.closeAndVerify(url, password: password)
        #expect(try ArchiveReader(url, password: password).read("empty.txt", limit: 64).isEmpty)
        #expect(throws: (any Error).self) { try ArchiveReader(url, password: "incorrect").read("data.txt", limit: 64) }
    }

    @Test func shortChineseZIPNamesAndUnicode() throws {
        for encoding in [ArchiveEncoding.gb, .big5] {
            let bytes = try #require("文件/中文.txt\n".data(using: encoding.encoding))
            #expect(ArchiveEncoding.detect(bytes) == encoding)
        }
        #expect(ArchiveEncoding.detect(Data()) == .utf8)
    }

    @Test func nestedCompressedTarHonorsScratchLimit() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "ArchiveFixtures")
        #expect(throws: ActionFailure.self) { try ArchiveReader(root.appending(path: "sample.tar.gz"), scratchLimit: 128) }
    }
}
