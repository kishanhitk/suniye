import Foundation

/// The events that a second process of the app records for the process that sends them, such as
/// a keyboard extension and its app. The writer adds one line for each event, and the sender takes
/// all of the lines at once. A lock on the file keeps the two processes apart. Each lock lasts for
/// one write or one read only: iOS ends a suspended process that holds a lock on a file in a
/// shared container.
public final class AnalyticsSpool: Sendable {
    /// Past this size the writer drops the oldest events, because the app can stay closed for weeks.
    static let maxBytes: UInt64 = 512 * 1024

    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Adds the event at the end. Does nothing when the file cannot be written.
    public func append(_ event: EncodedEvent) {
        guard var line = try? JSONEncoder().encode(event) else { return }
        line.append(UInt8(ascii: "\n"))
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        withLock(creating: true) { handle in
            if try handle.seekToEnd() + UInt64(line.count) > Self.maxBytes {
                try Self.dropOldest(in: handle)
            }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        }
    }

    /// Keeps the newest whole lines that fit in half of `maxBytes`, so that the next writes do not
    /// trim again.
    private static func dropOldest(in handle: FileHandle) throws {
        try handle.seek(toOffset: 0)
        let data = try handle.readToEnd() ?? Data()
        let start = data.index(data.endIndex, offsetBy: -min(data.count, Int(maxBytes / 2)))
        let kept: Data
        if start == data.startIndex {
            kept = data
        } else if let newline = data[data.index(before: start)...].firstIndex(of: UInt8(ascii: "\n")) {
            kept = data[data.index(after: newline)...]
        } else {
            kept = Data()
        }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: kept)
    }

    /// The events that wait, oldest first. The spool is empty afterward.
    public func takeAll() -> [EncodedEvent] {
        var data = Data()
        withLock(creating: false) { handle in
            let read = try handle.readToEnd() ?? Data()
            try handle.truncate(atOffset: 0)
            data = read
        }
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(EncodedEvent.self, from: Data($0)) }
    }

    private func withLock(creating: Bool, _ body: (FileHandle) throws -> Void) {
        let flags = O_RDWR | O_CLOEXEC | (creating ? O_CREAT : 0)
        let descriptor = open(fileURL.path(percentEncoded: false), flags, 0o600)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(descriptor, LOCK_EX) == 0 else { return }
        defer { flock(descriptor, LOCK_UN) }
        try? body(handle)
    }
}

/// Analytics for a process that does not send events itself, such as an app extension. It records
/// each event in a spool, and the app's `AnalyticsClient` sends it. The opt-out and the server's
/// directive come from the settings that the app keeps.
public final class SpoolingAnalytics: @unchecked Sendable {
    private let spool: AnalyticsSpool
    private let store: AnalyticsSettingsStore
    private let isDebug: Bool
    private let lock = NSLock()
    private var session = AnalyticsSession(now: Date())

    public init(spool: AnalyticsSpool, store: AnalyticsSettingsStore, isDebug: Bool) {
        self.spool = spool
        self.store = store
        self.isDebug = isDebug
    }

    /// Records the event. Does nothing when sharing is off, in a debug build, or when the server
    /// stopped analytics. Sharing is on before the app first runs, as it is by default.
    public func track(_ event: AnalyticsEvent) {
        guard !isDebug, store.peek()?.enabled ?? true else { return }
        let directive = store.loadDirective()
        guard directive?.disabled != true else { return }
        if let rate = directive?.sampleRate, Double.random(in: 0..<1) >= rate { return }
        let now = Date()
        lock.lock()
        let sessionID = session.record(at: now)
        lock.unlock()
        let encoded = EncodedEvent(
            event: event,
            eventID: UUID().uuidString,
            eventTS: Int64(now.timeIntervalSince1970 * 1000),
            sessionID: sessionID
        )
        #if os(macOS)
        spool.append(encoded)
        #else
        // A keyboard records its last events as iOS suspends it, and iOS ends a suspended process
        // that holds a lock on a file in a shared container.
        let write = ExpiringWrite()
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Record an analytics event") { [spool] expired in
            write.run(expired: expired) { spool.append(encoded) }
        }
        #endif
    }
}

#if !os(macOS)
/// One write in an expiring activity. Before iOS suspends the process, it calls the activity's
/// block again with `expired` true. That call waits for a write that runs, and stops a write that
/// has not started.
private final class ExpiringWrite: @unchecked Sendable {
    private let lock = NSLock()
    private var expired = false

    func run(expired: Bool, _ write: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if expired {
            self.expired = true
        } else if !self.expired {
            write()
        }
    }
}
#endif
