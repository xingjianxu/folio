import Foundation

/// Only unmarked ZIP paths participate. File contents and names with an
/// explicit Unicode representation are never passed through this decoder.
enum ArchiveEncoding: String, CaseIterable, Codable, Sendable {
    case automatic = "自动检测", utf8 = "UTF-8", gb = "GB18030", big5 = "Big5"
    case japanese = "Shift_JIS", korean = "EUC-KR", western = "Windows-1252", oem = "CP437"

    var title: String {
        switch self {
        case .gb: "简体中文（GB18030 / GBK）"
        case .big5: "繁体中文（Big5）"
        case .japanese: "日文（Shift_JIS）"
        case .korean: "韩文（EUC-KR）"
        default: rawValue
        }
    }

    var encoding: String.Encoding {
        switch self {
        case .automatic, .utf8: .utf8
        case .gb: SourceEncoding.gb18030.encoding
        case .big5: Self.encoding(.big5)
        case .japanese: .shiftJIS
        case .korean: Self.encoding(.EUC_KR)
        case .western: .windowsCP1252
        case .oem: Self.encoding(.dosLatinUS)
        }
    }

    private static func encoding(_ value: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(UInt32(value.rawValue)))
    }

    static func detect(_ sample: Data) -> Self {
        guard !sample.isEmpty else { return .utf8 }
        var status: Int32 = 0
        var count: Int32 = 0
        // ICU borrows the sample, including while reading the ranked matches.
        return sample.withUnsafeBytes { raw in
            guard let detector = ucsdet_open(&status) else { return .gb }
            defer { ucsdet_close(detector) }
            ucsdet_setText(detector, raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count), &status)
            if let matches = ucsdet_detectAll(detector, &count, &status), status <= 0 {
                for i in 0..<Int(count) {
                    guard let match = matches[i], let name = ucsdet_getName(match, &status),
                          ucsdet_getConfidence(match, &status) >= 20, status <= 0 else { continue }
                    let label = String(cString: name)
                    if let candidate = allCases.first(where: { $0.rawValue.caseInsensitiveCompare(label) == .orderedSame }),
                       String(data: sample, encoding: candidate.encoding) != nil { return candidate }
                }
            }
            // Short filenames often score equally across several code pages.
            // Prefer the common Chinese Windows encodings, keeping a manual override.
            let commonBig5 = sample.filter { (0xa4...0xa5).contains($0) }.count >= 2
            let fallback: [Self] = commonBig5 ? [.big5, .gb, .japanese, .oem] : [.gb, .big5, .japanese, .oem]
            return fallback.first { String(data: sample, encoding: $0.encoding) != nil } ?? .oem
        }
    }
}
