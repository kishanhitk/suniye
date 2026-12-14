import CryptoKit
import Foundation

enum ModelDownloadProgressEstimator {
    static func estimate(
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64,
        responseExpectedLength: Int64?,
        fallbackExpectedSize: Int64
    ) -> Double? {
        let expectedBytes: Int64
        if totalBytesExpectedToWrite > 0 {
            expectedBytes = totalBytesExpectedToWrite
        } else if let responseExpectedLength, responseExpectedLength > 0 {
            expectedBytes = responseExpectedLength
        } else if fallbackExpectedSize > 0 {
            expectedBytes = fallbackExpectedSize
        } else {
            return nil
        }

        guard totalBytesWritten >= 0 else {
            return nil
        }

        return min(max(Double(totalBytesWritten) / Double(expectedBytes), 0), 1)
    }
}

nonisolated enum ModelDownloadSupport {
    /// Streams the file through SHA-256 in 4 MB reads; model files run to gigabytes. Each read is
    /// autoreleased, so it drains in its own pool, or memory grows to the size of the file.
    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer {
            try? handle.close()
        }
        var hasher = SHA256()
        var reading = true
        while reading {
            reading = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                try Task.checkCancellation()
                hasher.update(data: chunk)
                return true
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
