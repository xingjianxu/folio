import Darwin
import Foundation
import Network
import os

/// Non-blocking HTTP/1.0 client over `NWConnection` for a private, local rclone control socket.
/// Only typed JSON bodies cross this channel. Never surface a server error body (it can echo the request).
struct LocalControlSocket: Sendable {
    struct EmptyBody: Encodable, Sendable {}
    struct EmptyResponse: Decodable, Sendable {}

    let path: String
    private static let maxResponseBytes = 4 * 1024 * 1024
    private static let queue = DispatchQueue(label: "cn.bixlab.Folio.controlSocket", qos: .userInitiated)

    private func connectUnix(_ fd: Int32) throws -> Int32 {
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
        guard (try? connectUnix(fd)) == -1, errno == ECONNREFUSED,
              lstat(path, &after) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino else { return false }
        return unlink(path) == 0
    }

    private final class RequestDriver: @unchecked Sendable {
        private let queue: DispatchQueue
        private let connection: NWConnection
        private let request: Data
        private let timeout: TimeInterval
        private let continuation: CheckedContinuation<Data, Error>
        private var timer: DispatchSourceTimer?
        private var buffer = Data()
        private var finished = false

        init(queue: DispatchQueue, path: String, request: Data, timeout: TimeInterval,
             continuation: CheckedContinuation<Data, Error>) {
            self.queue = queue
            self.connection = NWConnection(to: .unix(path: path), using: .tcp)
            self.request = request
            self.timeout = timeout
            self.continuation = continuation
        }

        func start() {
            queue.async { [self] in
                guard !finished else { return }
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + max(0.05, timeout))
                timer.setEventHandler { [weak self] in
                    self?.finish(.failure(MountFailure.pending))
                }
                self.timer = timer
                timer.resume()

                connection.stateUpdateHandler = { [weak self] state in
                    guard let self, !self.finished else { return }
                    switch state {
                    case .ready:
                        self.receiveNext()
                        self.sendRequest()
                    case .waiting, .failed:
                        self.finish(.failure(MountFailure.pending))
                    case .cancelled:
                        self.finish(.failure(CancellationError()))
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        }

        func cancel() {
            queue.async { [self] in
                finish(.failure(CancellationError()))
            }
        }

        private func sendRequest() {
            connection.send(content: request, completion: .contentProcessed { [weak self] error in
                guard let self, !self.finished else { return }
                if error != nil {
                    self.finish(.failure(MountFailure.pending))
                }
            })
        }

        private func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self, !self.finished else { return }
                if let data, !data.isEmpty {
                    guard self.buffer.count + data.count <= LocalControlSocket.maxResponseBytes else {
                        self.finish(.failure(MountFailure.pending))
                        return
                    }
                    self.buffer.append(data)
                }
                if isComplete {
                    self.finish(.success(self.buffer))
                    return
                }
                if error != nil {
                    self.finish(.failure(MountFailure.pending))
                    return
                }
                self.receiveNext()
            }
        }

        private func finish(_ result: Result<Data, Error>) {
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(with: result)
        }
    }

    func post<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        _ method: String,
        _ parameters: Request = EmptyBody(),
        as responseType: Response.Type = Response.self,
        timeout: TimeInterval = 30
    ) async throws -> Response {
        try Task.checkCancellation()
        let pathBytes = path.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw MountFailure.pending
        }
        let body = try JSONEncoder().encode(parameters)
        let header = "POST /\(method) HTTP/1.0\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(capacity: header.utf8.count + body.count)
        payload.append(contentsOf: header.utf8)
        payload.append(body)

        let cancelBox = OSAllocatedUnfairLock<(driver: RequestDriver?, cancelled: Bool)>(initialState: (nil, false))
        let response: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let driver = RequestDriver(
                    queue: Self.queue,
                    path: path,
                    request: payload,
                    timeout: timeout,
                    continuation: continuation
                )
                let shouldCancel = cancelBox.withLock { state -> Bool in
                    state.driver = driver
                    return state.cancelled
                }
                if shouldCancel {
                    driver.cancel()
                } else {
                    driver.start()
                }
            }
        } onCancel: {
            let driver = cancelBox.withLock { state -> RequestDriver? in
                state.cancelled = true
                return state.driver
            }
            driver?.cancel()
        }

        guard let boundary = response.range(of: Data("\r\n\r\n".utf8)) else {
            throw MountFailure.pending
        }
        let statusLine = String(decoding: response[..<boundary.lowerBound], as: UTF8.self)
        guard statusLine.hasPrefix("HTTP/1.0 200 ") || statusLine.hasPrefix("HTTP/1.1 200 ") else {
            throw MountFailure.pending
        }
        let responseBody = response[boundary.upperBound...]
        do {
            return try JSONDecoder().decode(Response.self, from: responseBody)
        } catch {
            throw MountFailure.pending
        }
    }
}
