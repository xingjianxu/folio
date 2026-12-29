import Foundation

enum LocalAccessMessage {
    static let localFiles = "Folio 无权访问此位置。请检查文件权限和 Folio 的 macOS 隐私授权。"

    static func connectionFailure(_ error: Error) -> String {
        switch error {
        case CocoaError.fileReadNoPermission, POSIXError.EACCES, POSIXError.EPERM: localFiles
        default: error.localizedDescription
        }
    }
}
