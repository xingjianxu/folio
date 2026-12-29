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
    }
}
