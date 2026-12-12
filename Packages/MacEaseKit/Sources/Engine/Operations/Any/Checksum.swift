import CryptoKit
import Darwin
import Formats
import Foundation
import MenuCatalog

enum Checksum {
    private static let chunkSize = 1 << 20

    static func text(for url: URL, algorithm: ChecksumAlgorithm, context: ItemContext) throws -> ItemResult {
        .text(
            "\(try digest(of: url, algorithm: algorithm, progress: context.progress))  \(url.lastPathComponent)",
            .clipboard)
    }

    static func digest(of url: URL, algorithm: ChecksumAlgorithm, progress: (Double) -> Void) throws -> String {
        switch algorithm {
        case .sha256: try hex(of: url, hasher: SHA256(), progress: progress)
        case .sha1: try hex(of: url, hasher: Insecure.SHA1(), progress: progress)
        case .sha512: try hex(of: url, hasher: SHA512(), progress: progress)
        case .md5: try hex(of: url, hasher: Insecure.MD5(), progress: progress)
        }
    }

    private static func hex<H: HashFunction>(of url: URL, hasher: H, progress: (Double) -> Void) throws -> String {
        var hasher = hasher
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let total = max(Int64(1), metadata.st_size)
        let bufferSize = min(chunkSize, max(4_096, Int(min(total, Int64(chunkSize)))))
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 64)
        defer { buffer.deallocate() }
        var processed: Int64 = 0
        while true {
            try Task.checkCancellation()
            let count = read(fd, buffer, bufferSize)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
            processed += Int64(count)
            progress(Double(processed) / Double(total))
        }
        return hasher.finalize().hexEncoded
    }
}
