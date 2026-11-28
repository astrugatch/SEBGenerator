import Foundation
import zlib

enum GzipError: LocalizedError {
    case initializationFailed
    case compressionFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .initializationFailed:
            return "Failed to initialize the gzip compression stream."
        case .compressionFailed(let code):
            return "Gzip compression failed with zlib status code \(code)."
        }
    }
}

extension Data {
    /// Compresses Data into a standard RFC 1952 gzip archive.
    func gzipped() throws -> Data {
        guard !self.isEmpty else { return Data() }

        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16, // +16 instructs zlib to include a gzip header and CRC32 footer
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )

        guard initStatus == Z_OK else {
            throw GzipError.initializationFailed
        }
        defer {
            deflateEnd(&stream)
        }

        let chunkSize = 16_384
        var compressed = Data()

        try self.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddress)
            stream.avail_in = uInt(self.count)

            let outputBuffer = UnsafeMutablePointer<Bytef>.allocate(capacity: chunkSize)
            defer { outputBuffer.deallocate() }

            var deflateStatus: Int32 = Z_OK
            repeat {
                stream.next_out = outputBuffer
                stream.avail_out = uInt(chunkSize)

                deflateStatus = deflate(&stream, Z_FINISH)
                if deflateStatus != Z_OK && deflateStatus != Z_STREAM_END {
                    throw GzipError.compressionFailed(deflateStatus)
                }

                let bytesWritten = chunkSize - Int(stream.avail_out)
                compressed.append(outputBuffer, count: bytesWritten)
            } while deflateStatus != Z_STREAM_END
        }

        return compressed
    }
}
