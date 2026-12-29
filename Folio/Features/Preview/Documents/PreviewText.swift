import Foundation

/// Immutable read window. Reinterpreting the bytes never reopens a path or writes a file.
struct PreviewText: Equatable, Sendable {
    static let limit = 64 * 1024
    let bytes: Data
    let truncated: Bool
    let name: String
    var resource: FolioResource?

    var encoding: SourceEncoding { SourceEncoding.detect(bytes) }
    var value: String? { encoding.decode(bytes, truncated: truncated) }
}

enum SourceEncoding: String, CaseIterable, Sendable {
    case utf8 = "UTF-8", littleEndian = "UTF-16 LE", bigEndian = "UTF-16 BE"
    case gb18030 = "GB18030", latin1 = "ISO-8859-1"

    var encoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .littleEndian: .utf16LittleEndian
        case .bigEndian: .utf16BigEndian
        case .gb18030:
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                UInt32(CFStringEncodings.GB_18030_2000.rawValue)))
        case .latin1: .isoLatin1
        }
    }

    var byteOrderMark: [UInt8] {
        switch self {
        case .utf8: [0xef, 0xbb, 0xbf]
        case .littleEndian: [0xff, 0xfe]
        case .bigEndian: [0xfe, 0xff]
        default: []
        }
    }

    static func detect(_ bytes: Data) -> Self {
        if bytes.starts(with: littleEndian.byteOrderMark) { return .littleEndian }
        if bytes.starts(with: bigEndian.byteOrderMark) { return .bigEndian }
        return .utf8
    }

    func decode(_ bytes: Data, truncated: Bool = false) -> String? {
        var body = bytes[...]
        if body.starts(with: byteOrderMark) { body = body.dropFirst(byteOrderMark.count) }
        // Foundation silently accepts an odd trailing UTF-16 byte. Require
        // whole code units, then trim only a partial character at the read cap.
        if self == .littleEndian || self == .bigEndian, !body.count.isMultiple(of: 2) {
            guard truncated else { return nil }
            body = body.dropLast()
        }
        if let value = String(data: body, encoding: encoding) {
            return value.utf8.contains(0) ? nil : value
        }
        guard truncated else { return nil }
        for length in 1...3 where length <= body.count && isPartial(body.suffix(length)) {
            if let value = String(data: body.dropLast(length), encoding: encoding) {
                return value.utf8.contains(0) ? nil : value
            }
        }
        return nil
    }

    private func isPartial(_ tail: Data) -> Bool {
        guard let first = tail.first else { return false }
        switch self {
        case .utf8:
            guard (0xc2...0xf4).contains(first), (~first).leadingZeroBitCount > tail.count,
                  tail.dropFirst().allSatisfy({ $0 & 0xc0 == 0x80 }) else { return false }
            guard let second = tail.dropFirst().first else { return true }
            switch first {
            case 0xe0: return second >= 0xa0
            case 0xed: return second < 0xa0
            case 0xf0: return second >= 0x90
            case 0xf4: return second < 0x90
            default: return true
            }
        case .littleEndian, .bigEndian:
            guard tail.count == 2, let last = tail.last else { return false }
            return (0xd8...0xdb).contains(self == .bigEndian ? first : last)
        case .gb18030:
            guard (0x81...0xfe).contains(first) else { return false }
            guard let second = tail.dropFirst().first else { return true }
            return (0x30...0x39).contains(second) && tail.dropFirst(2).allSatisfy { (0x81...0xfe).contains($0) }
        case .latin1: return false
        }
    }
}
