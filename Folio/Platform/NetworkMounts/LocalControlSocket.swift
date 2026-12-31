import Darwin
import Foundation

/// Minimal HTTP/1.0 client for a private, local rclone control socket. Only JSON bodies
/// cross this channel. Never surface a server error body (it can echo the request).
struct LocalControlSocket {
    let path: String

    private func connect(_ fd: Int32) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw MountFailure.pending }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map(UInt8.init(bitPattern:))) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    func removeIfOrphaned() -> Bool {
        var before = stat(), after = stat()
        guard lstat(path, &before) == 0 else { return errno == ENOENT }
        guard before.st_mode & S_IFMT == S_IFSOCK, before.st_uid == getuid() else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
        guard (try? connect(fd)) == -1, errno == ECONNREFUSED,
              lstat(path, &after) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino else { return false }
        return unlink(path) == 0
    }

    func post(_ method: String, _ parameters: [String: Any] = [:], timeout: Int = 30) throws -> [String: Any] {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MountFailure.pending }
        defer { close(fd) }
        var limit = timeval(tv_sec: timeout, tv_usec: 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout.size(ofValue: limit)))
        }
        guard try connect(fd) == 0 else { throw MountFailure.pending }
        let body = try JSONSerialization.data(withJSONObject: parameters)
        let header = "POST /\(method) HTTP/1.0\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        try (Data(header.utf8) + body).withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let n = send(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent, 0)
                guard n > 0 else { throw MountFailure.pending }
                sent += n
            }
        }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count >= 0, response.count < 4 * 1024 * 1024 else { throw MountFailure.pending }
            if count == 0 { break }
            response.append(contentsOf: buffer.prefix(count))
        }
        guard let boundary = response.range(of: Data("\r\n\r\n".utf8)),
              String(decoding: response[..<boundary.lowerBound], as: UTF8.self).hasPrefix("HTTP/1.0 200 "),
              let object = try? JSONSerialization.jsonObject(with: response[boundary.upperBound...]) as? [String: Any]
        else { throw MountFailure.pending }
        return object
    }
}
