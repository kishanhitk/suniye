import Darwin
import Foundation

public enum SocketIOError: Error, Equatable {
    case timedOut
    /// The other side closed the connection.
    case closed
    case tooLong
    case failed(Int32)
}

/// Blocking reads and writes on a socket, for a dispatch thread or a command
/// line tool, never for a Swift task.
public enum SocketIO {
    /// A blocking call returns at least this often, so a deadline holds even
    /// when the other side sends one byte at a time.
    static let pollInterval: TimeInterval = 1

    /// False when the socket takes no options: macOS refuses them with
    /// EINVAL once the other side has closed it. A write to such a socket
    /// would raise SIGPIPE, so the caller must close it without writing.
    public static func prepare(_ descriptor: Int32) -> Bool {
        var on: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            return false
        }
        setTimeout(descriptor, SO_RCVTIMEO, seconds: pollInterval)
        setTimeout(descriptor, SO_SNDTIMEO, seconds: pollInterval)
        return true
    }

    /// The bytes before the first newline. Fails after `deadline`, past
    /// `limit` bytes, or when the other side closes first.
    public static func readLine(_ descriptor: Int32, limit: Int, deadline: Date) throws -> Data {
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                let chunk = buffer[0..<count]
                if let newline = chunk.firstIndex(of: 0x0A) {
                    line.append(contentsOf: chunk[chunk.startIndex..<newline])
                    guard line.count <= limit else { throw SocketIOError.tooLong }
                    return line
                }
                line.append(contentsOf: chunk)
                guard line.count <= limit else { throw SocketIOError.tooLong }
            } else if count == 0 {
                throw SocketIOError.closed
            } else {
                let code = errno
                guard code == EINTR || code == EAGAIN || code == EWOULDBLOCK else { throw SocketIOError.failed(code) }
            }
            if Date() >= deadline {
                throw SocketIOError.timedOut
            }
        }
    }

    /// One deadline for all of `data`, also when the other side reads it
    /// slowly, a little at a time.
    public static func writeAll(_ descriptor: Int32, _ data: Data, deadline: Date) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, base + offset, raw.count - offset)
                if written > 0 {
                    offset += written
                } else {
                    let code = errno
                    if written < 0, code == EPIPE {
                        throw SocketIOError.closed
                    }
                    guard written < 0, code == EINTR || code == EAGAIN || code == EWOULDBLOCK else {
                        throw SocketIOError.failed(code)
                    }
                }
                if offset < raw.count, Date() >= deadline {
                    throw SocketIOError.timedOut
                }
            }
        }
    }

    private static func setTimeout(_ descriptor: Int32, _ option: Int32, seconds: TimeInterval) {
        var value = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<timeval>.size))
    }
}
