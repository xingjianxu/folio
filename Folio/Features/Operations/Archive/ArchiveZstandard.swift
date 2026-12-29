import Darwin
import Foundation
import libzstd

/// macOS libarchive delegates its zstd filter to an external executable.
/// Supply decoded chunks ourselves so a compressed TAR stays in-process.
final class ArchiveZstandard {
    private let stream: OpaquePointer
    private let descriptor: Int32
    private let input = UnsafeMutableRawPointer.allocate(byteCount: ZSTD_DStreamInSize(), alignment: 16)
    private let output = UnsafeMutableRawPointer.allocate(byteCount: ZSTD_DStreamOutSize(), alignment: 16)
    private var cursor = ZSTD_inBuffer()
    private var complete = false

    init(_ fd: Int32) throws {
        guard let stream = ZSTD_createDStream() else { throw ArchiveReader.invalid }
        self.stream = stream
        descriptor = fd
        guard ZSTD_isError(ZSTD_initDStream(stream)) == 0,
              ZSTD_isError(ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, 27)) == 0 else {
            throw ArchiveReader.invalid
        }
    }

    deinit {
        ZSTD_freeDStream(stream)
        input.deallocate()
        output.deallocate()
    }

    func attach(to archive: OpaquePointer) throws {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = archive_read_open(archive, context, nil, { _, opaque, buffer in
            guard let opaque, let buffer else { return -1 }
            let decoder = Unmanaged<ArchiveZstandard>.fromOpaque(opaque).takeUnretainedValue()
            do {
                let count = try decoder.next()
                buffer.pointee = UnsafeRawPointer(decoder.output)
                return count
            } catch { return -1 }
        }, nil)
        guard status == 0 else { throw ArchiveReader.invalid }
    }

    func next() throws -> Int {
        while true {
            try Task.checkCancellation()
            if cursor.pos == cursor.size {
                let count = read(descriptor, input, ZSTD_DStreamInSize())
                if count == 0 && complete { return 0 }
                guard count > 0 else { throw ArchiveReader.invalid }
                cursor = ZSTD_inBuffer(src: UnsafeRawPointer(input), size: count, pos: 0)
            }
            var decoded = ZSTD_outBuffer(dst: output, size: ZSTD_DStreamOutSize(), pos: 0)
            let status = ZSTD_decompressStream(stream, &decoded, &cursor)
            guard ZSTD_isError(status) == 0 else { throw ArchiveReader.invalid }
            complete = status == 0
            if decoded.pos != 0 { return decoded.pos }
        }
    }
}
