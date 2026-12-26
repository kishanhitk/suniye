import Darwin
import Foundation

/// Sends one request to the app and waits for its answer. It blocks the
/// calling thread.
public struct ControlClient: Sendable {
    public enum Failure: Error, Equatable {
        /// No app listens: the socket file is missing, or nobody serves it.
        case notListening
        case timedOut
        case failed(String)
    }

    public let socketPath: String

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    /// Fails with `ControlError` `path_too_long` before it tries to connect.
    public func send(_ request: Data, timeout: TimeInterval) throws -> Data {
        let address = try SocketAddress(path: socketPath)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw Failure.failed("socket() failed: \(String(cString: strerror(errno)))")
        }
        defer { close(descriptor) }
        guard SocketIO.prepare(descriptor) else {
            throw Failure.failed("Cannot set up the socket: \(String(cString: strerror(errno)))")
        }
        let connected = address.withSockaddr { connect(descriptor, $0, $1) }
        if connected != 0 {
            let code = errno
            if code == ENOENT || code == ECONNREFUSED {
                throw Failure.notListening
            }
            throw Failure.failed("connect() failed: \(String(cString: strerror(code)))")
        }
        let deadline = Date().addingTimeInterval(timeout)
        do {
            try SocketIO.writeAll(descriptor, request, deadline: deadline)
            return try SocketIO.readLine(descriptor, limit: .max, deadline: deadline)
        } catch SocketIOError.timedOut {
            throw Failure.timedOut
        } catch SocketIOError.closed {
            throw Failure.failed("Suniye closed the connection with no answer.")
        } catch let SocketIOError.failed(code) {
            throw Failure.failed("The connection to Suniye failed: \(String(cString: strerror(code)))")
        }
    }
}
