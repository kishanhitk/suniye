import Darwin
import Foundation
import SuniyeControl

/// Serves the command line socket. Of two copies of one variant, the first to
/// take the owner lock serves; the kernel drops the lock when that copy quits
/// or crashes. Blocking socket calls run on dispatch threads; only the
/// handler runs on the main actor.
final class ControlServer {
    enum Start: Equatable {
        case serving
        /// Another copy of this variant serves the socket.
        case notOwner
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static let readSeconds: TimeInterval = 10
    static let writeSeconds: TimeInterval = 10

    private let socketURL: URL
    private let lockURL: URL
    private let handle: @MainActor (Data) async -> Data
    private let acceptQueue = DispatchQueue(label: "dev.suniye.control.accept")
    private let connectionQueue = DispatchQueue(label: "dev.suniye.control.connection", attributes: .concurrent)
    private var lockDescriptor: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    init(socketURL: URL, lockURL: URL, handle: @escaping @MainActor (Data) async -> Data) {
        self.socketURL = socketURL
        self.lockURL = lockURL
        self.handle = handle
    }

    deinit {
        stop()
    }

    func start() throws -> Start {
        precondition(acceptSource == nil, "the server already runs")
        let address = try SocketAddress(path: socketURL.path)
        try Self.preparePrivateFolder(socketURL.deletingLastPathComponent())

        let lock = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else {
            throw Failure(description: "cannot open \(lockURL.path): \(Self.errorText(errno))")
        }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(lock)
            if code == EWOULDBLOCK {
                return .notOwner
            }
            throw Failure(description: "cannot lock \(lockURL.path): \(Self.errorText(code))")
        }

        // Only a copy that held the lock leaves a socket file, and it is gone.
        unlink(socketURL.path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else {
            close(lock)
            throw Failure(description: "socket() failed: \(Self.errorText(errno))")
        }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        let bound = address.withSockaddr { bind(listener, $0, $1) }
        guard bound == 0, chmod(socketURL.path, 0o600) == 0, listen(listener, 16) == 0 else {
            let code = errno
            close(listener)
            unlink(socketURL.path)
            close(lock)
            throw Failure(description: "cannot serve \(socketURL.path): \(Self.errorText(code))")
        }
        _ = fcntl(listener, F_SETFL, fcntl(listener, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptWaitingConnections(on: listener)
        }
        source.setCancelHandler {
            close(listener)
        }
        source.resume()
        acceptSource = source
        lockDescriptor = lock
        return .serving
    }

    /// The socket file goes before the lock, so a copy that takes the lock
    /// next never loses its own socket file to this one.
    func stop() {
        guard let source = acceptSource else { return }
        acceptSource = nil
        source.cancel()
        unlink(socketURL.path)
        close(lockDescriptor)
        lockDescriptor = -1
    }

    private func acceptWaitingConnections(on listener: Int32) {
        while true {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            _ = fcntl(connection, F_SETFL, fcntl(connection, F_GETFL) & ~O_NONBLOCK)
            connectionQueue.async { [handle, connectionQueue] in
                Self.serve(connection, handle: handle, writeQueue: connectionQueue)
            }
        }
    }

    /// Reads one request, lets the handler answer on the main actor, and
    /// writes the answer. The connection owns its descriptor and closes it.
    private static func serve(_ connection: Int32, handle: @escaping @MainActor (Data) async -> Data, writeQueue: DispatchQueue) {
        // A client that closed before this point gets no answer: its socket
        // takes no options, and a write to it would raise SIGPIPE.
        guard SocketIO.prepare(connection), peerIsThisUser(connection) else {
            close(connection)
            return
        }
        let request: Data
        do {
            request = try SocketIO.readLine(
                connection,
                limit: ControlProtocol.maximumRequestBytes,
                deadline: Date().addingTimeInterval(readSeconds)
            )
        } catch {
            close(connection)
            return
        }
        Task { @MainActor in
            let response = await handle(request)
            writeQueue.async {
                try? SocketIO.writeAll(connection, response, deadline: Date().addingTimeInterval(writeSeconds))
                close(connection)
            }
        }
    }

    private static func peerIsThisUser(_ connection: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(connection, &uid, &gid) == 0 && uid == getuid()
    }

    /// The socket's folder: this user's, mode 0700.
    private static func preparePrivateFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var status = stat()
        guard stat(folder.path, &status) == 0 else {
            throw Failure(description: "cannot read \(folder.path): \(errorText(errno))")
        }
        guard status.st_uid == getuid() else {
            throw Failure(description: "\(folder.path) belongs to another user")
        }
        guard chmod(folder.path, 0o700) == 0 else {
            throw Failure(description: "cannot set the mode of \(folder.path): \(errorText(errno))")
        }
    }

    private static func errorText(_ code: Int32) -> String {
        String(cString: strerror(code))
    }
}
