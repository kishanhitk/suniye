import XCTest
@testable import SuniyeAnalytics

/// Events from `track` to the ingest endpoint, with only the network stubbed.
final class AnalyticsFlowTests: XCTestCase {
    private static let endpoint = URL(string: "https://ingest.suniye.test/v1/events")!

    override func setUp() {
        super.setUp()
        IngestServer.reset(answer: "{}")
    }

    private struct Install {
        let client: AnalyticsClient
        let queue: EventQueue
        /// Another process of the app, such as its keyboard.
        let keyboard: SpoolingAnalytics
    }

    /// A fresh install: its own queue file, spool and settings, with sharing on.
    private func makeInstall(isDebug: Bool = false) -> Install {
        let name = "suniye-analytics-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IngestServer.self]
        let queue = EventQueue(fileURL: root.appendingPathComponent("queue.jsonl"))
        let spool = AnalyticsSpool(fileURL: root.appendingPathComponent("spool.jsonl"))
        let client = AnalyticsClient(
            identity: AnalyticsIdentity(installID: "install-1", appVersion: "0.0.82", build: "82", channel: "stable", isDebug: isDebug, device: nil),
            store: AnalyticsSettingsStore(userDefaults: UserDefaults(suiteName: name)!),
            queue: queue,
            uploader: AnalyticsUploader(endpoint: Self.endpoint, session: URLSession(configuration: configuration)),
            spool: spool
        )
        let keyboard = SpoolingAnalytics(spool: spool, store: AnalyticsSettingsStore(userDefaults: UserDefaults(suiteName: name)!), isDebug: isDebug)
        return Install(client: client, queue: queue, keyboard: keyboard)
    }

    private func makeClient(isDebug: Bool = false) -> (AnalyticsClient, EventQueue) {
        let install = makeInstall(isDebug: isDebug)
        return (install.client, install.queue)
    }

    /// The client writes the queue file off the caller's thread; a check that
    /// nothing was sent waits for those writes first.
    private func afterPendingWrites() async {
        try? await Task.sleep(for: .milliseconds(200))
    }

    private func track(_ client: AnalyticsClient, _ queue: EventQueue, _ count: Int) async {
        let before = queue.count
        for _ in 0 ..< count {
            client.track(.dictationEmpty(reason: .noSpeech))
        }
        for _ in 0 ..< 200 where queue.count < before + count {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testEventsGoOutAsOneBatchAndTheServerCanStopThem() async throws {
        let (client, queue) = makeClient()
        await track(client, queue, 2)
        IngestServer.reset(answer: #"{"disabled":true}"#)

        await client.flush()

        let batch = try XCTUnwrap(IngestServer.bodies.first)
        XCTAssertEqual(IngestServer.bodies.count, 1)
        XCTAssertEqual(batch["install_id"] as? String, "install-1")
        let events = try XCTUnwrap(batch["events"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["name"] as? String }, ["dictation_empty", "dictation_empty"])
        XCTAssertEqual(queue.count, 0, "sent events leave the queue")

        client.track(.dictationEmpty(reason: .noSpeech))
        await afterPendingWrites()
        await client.flush()
        XCTAssertEqual(queue.count, 0)
        XCTAssertEqual(IngestServer.bodies.count, 1, "the server's kill switch stops sending")
    }

    func testNothingIsSentWhenSharingIsOffOrTheBuildIsADebugBuild() async {
        let (client, queue) = makeClient()
        await track(client, queue, 1)
        client.setEnabled(false)
        client.track(.dictationEmpty(reason: .noSpeech))

        let (debugClient, debugQueue) = makeClient(isDebug: true)
        debugClient.track(.dictationEmpty(reason: .noSpeech))

        await afterPendingWrites()
        await client.flush()
        await debugClient.flush()
        XCTAssertEqual(queue.count, 0, "turning sharing off drops the events not yet sent")
        XCTAssertEqual(debugQueue.count, 0)
        XCTAssertTrue(IngestServer.bodies.isEmpty)
    }

    func testTheKeyboardsEventsGoOutWithTheAppsAndStopWhenSharingIsOff() async throws {
        let install = makeInstall()
        install.keyboard.track(.dictationEmpty(reason: .noSpeech))
        install.keyboard.track(.dictationCancelled(stage: .recording))

        await install.client.flush()

        let batch = try XCTUnwrap(IngestServer.bodies.first)
        XCTAssertEqual(batch["install_id"] as? String, "install-1")
        let events = try XCTUnwrap(batch["events"] as? [[String: Any]])
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(Set(events.compactMap { $0["name"] as? String }), ["dictation_empty", "dictation_cancelled"])

        install.keyboard.track(.dictationEmpty(reason: .noSpeech))
        install.client.setEnabled(false)
        install.client.setEnabled(true)
        await install.client.flush()
        XCTAssertEqual(IngestServer.bodies.count, 1, "turning sharing off drops the keyboard's events not yet sent")

        install.client.setEnabled(false)
        // The flush waits for the drop, so the drop cannot remove the next event.
        await install.client.flush()
        install.keyboard.track(.dictationEmpty(reason: .noSpeech))
        install.client.setEnabled(true)
        await install.client.flush()
        XCTAssertEqual(IngestServer.bodies.count, 1, "the keyboard records nothing while sharing is off")

        install.keyboard.track(.dictationCancelled(stage: .recording))
        await install.client.flush()
        let last = try XCTUnwrap(IngestServer.bodies.last?["events"] as? [[String: Any]])
        XCTAssertEqual(last.compactMap { $0["name"] as? String }, ["dictation_cancelled"], "the keyboard records again when sharing is on")
    }

    func testAFullSpoolKeepsTheNewestEvents() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spool-\(UUID().uuidString).jsonl")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let spool = AnalyticsSpool(fileURL: url)
        func event(_ index: Int) -> EncodedEvent {
            EncodedEvent(event: .dictationEmpty(reason: .noSpeech), eventID: "\(index)", eventTS: Int64(index), sessionID: "session")
        }
        let lineBytes = try JSONEncoder().encode(event(99_999)).count + 1
        let count = 3 * Int(AnalyticsSpool.maxBytes) / lineBytes

        for index in 0 ..< count {
            spool.append(event(index))
        }

        let indices = spool.takeAll().compactMap { Int($0.eventID) }
        let first = try XCTUnwrap(indices.first)
        XCTAssertEqual(indices.last, count - 1, "the newest event stays")
        XCTAssertEqual(indices, Array(first ... count - 1), "the kept events are the newest, in order")
        XCTAssertGreaterThan(indices.count * lineBytes, Int(AnalyticsSpool.maxBytes) / 2 - lineBytes)
        XCTAssertTrue(spool.takeAll().isEmpty)
    }
}

/// The ingest endpoint: keeps each JSON body and answers 200 with the set answer.
final class IngestServer: URLProtocol {
    private static let lock = NSLock()
    private static var received: [[String: Any]] = []
    private static var answer = Data()

    static var bodies: [[String: Any]] {
        lock.withLock { received }
    }

    static func reset(answer: String) {
        lock.withLock {
            received = []
            self.answer = Data(answer.utf8)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let answer = Self.lock.withLock {
            Self.received.append(json)
            return Self.answer
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
