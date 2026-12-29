#if os(macOS)
import Foundation

/// Offsets are absolute byte positions, including for multi-byte UTF-8 queries.
struct BinaryPreview: Sendable {
    let read: LocalRead
    static let pageSize: UInt64 = 1024
    static let blockSize: UInt64 = 64 * 1024
    static let rowSize = 8

    struct Row: Identifiable, Sendable {
        let id: UInt64
        let hex: String
        let characters: String

        var line: String {
            let padded = hex.padding(toLength: rowSize * 3 - 1, withPad: " ", startingAt: 0)
            return "\(address(id))  \(padded)  \(characters)"
        }
    }

    struct Page: Sendable {
        let offset: UInt64
        let size: UInt64
        let rows: [Row]

        var number: UInt64 { offset / pageSize + 1 }
        var count: UInt64 { size == 0 ? 0 : (size - 1) / pageSize + 1 }
    }

    struct Extract: Identifiable, Sendable, Equatable {
        let id: UInt64
        let text: String
        let length: UInt64

        var range: Range<UInt64> { id..<(id + length) }
        var clipped: Bool { length > text.utf8.count }
    }

    struct Strings: Sendable {
        let items: [Extract]
        let next: UInt64?
    }

    static func address(_ offset: UInt64) -> String {
        String(format: "%08llX", offset)
    }

    @concurrent
    func page(containing position: UInt64) async throws -> Page {
        guard position < read.size || (position == 0 && read.size == 0) else {
            throw DirectoryFailure(.stale)
        }
        let offset = position - position % Self.pageSize
        let count = Int(min(read.size - offset, Self.pageSize))
        let bytes = try await read.read(offset: offset, count: count)
        let rows = stride(from: 0, to: count, by: Self.rowSize).map { index in
            let row = bytes[index..<min(index + Self.rowSize, count)]
            return Row(id: offset + UInt64(index),
                       hex: row.map { String(format: "%02X", $0) }.joined(separator: " "),
                       characters: String(decoding: row.map { Self.printable($0) ? $0 : 0x2E }, as: UTF8.self))
        }
        return Page(offset: offset, size: read.size, rows: rows)
    }

    /// Keep just enough overlap for a match starting on the last byte of a block.
    @concurrent
    func find(_ query: String, from start: UInt64) async throws -> Range<UInt64>? {
        let needle = Data(query.utf8)
        let length = UInt64(needle.count)
        guard length > 0, length <= read.size else { return nil }
        var offset = start
        while offset <= read.size - length {
            try Task.checkCancellation()
            let count = min(read.size - offset, Self.blockSize + length - 1)
            let bytes = try await read.read(offset: offset, count: Int(count))
            if let match = bytes.range(of: needle) {
                return (offset + UInt64(match.lowerBound))..<(offset + UInt64(match.upperBound))
            }
            offset += Self.blockSize
        }
        return nil
    }

    /// The extraction lease has ended. Check the displayed bytes on the new descriptor.
    func locate(_ item: Extract) async throws -> Range<UInt64> {
        let bytes = try await read.read(offset: item.id, count: item.text.utf8.count)
        guard bytes.elementsEqual(item.text.utf8), item.range.upperBound <= read.size else {
            throw DirectoryFailure(.stale)
        }
        return item.range
    }

    /// A run may span arbitrarily many blocks. Retain its offset and a short
    /// display prefix, and resume the next batch only after a delimiter.
    @concurrent
    func strings(from start: UInt64) async throws -> Strings {
        guard start <= read.size else { throw DirectoryFailure(.stale) }
        var items: [Extract] = []
        var prefix: [UInt8] = []
        var offset = start
        var run = start
        func appendRun() {
            if offset - run >= 4 {
                items.append(Extract(id: run, text: String(decoding: prefix, as: UTF8.self), length: offset - run))
            }
            prefix.removeAll(keepingCapacity: true)
        }
        while offset < read.size {
            try Task.checkCancellation()
            let count = Int(min(read.size - offset, Self.blockSize))
            let bytes = try await read.read(offset: offset, count: count)
            for byte in bytes {
                if Self.printable(byte) {
                    if prefix.count < 128 { prefix.append(byte) }
                } else {
                    if offset != run { appendRun() }
                    run = offset + 1
                    if items.count == 64 {
                        return Strings(items: items, next: run < read.size ? run : nil)
                    }
                }
                offset += 1
            }
        }
        appendRun()
        return Strings(items: items, next: nil)
    }

    private static func printable(_ byte: UInt8) -> Bool { (0x20...0x7E).contains(byte) }
}
#endif
