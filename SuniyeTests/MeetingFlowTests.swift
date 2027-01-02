import AVFoundation
import SQLite3
import SuniyeAnalytics
import SwiftUI
import Vision
import XCTest
@testable import Suniye

private let rate = MeetingAudioFormat.sampleRate

private func tone(_ seconds: Double, level: Float) -> [Float] {
    (0 ..< Int(seconds * Double(rate))).map { level * Float(sin(2 * Double.pi * 220 * Double($0) / Double(rate))) }
}

private func silence(_ seconds: Double) -> [Float] {
    Array(repeating: 0, count: Int(seconds * Double(rate)))
}

private func tone44k(_ seconds: Double, level: Float) -> [Float] {
    (0 ..< Int(seconds * 44_100)).map { level * Float(sin(2 * Double.pi * 220 * Double($0) / 44_100)) }
}

private func silence44k(_ seconds: Double) -> [Float] {
    Array(repeating: 0, count: Int(seconds * 44_100))
}

private let zoom = MeetingCallApp(name: "Zoom", bundleID: "us.zoom.xos", isBrowser: false)
private let faceTime = MeetingCallApp(name: "FaceTime", bundleID: "com.apple.FaceTime", isBrowser: false)
private let teams = MeetingCallApp(name: "Microsoft Teams", bundleID: "com.microsoft.teams2", isBrowser: false)
private let chrome = MeetingCallApp(name: "Chrome", bundleID: "com.google.Chrome", isBrowser: true)

private func holding(_ apps: MeetingCallApp...) -> [MicrophoneUser] {
    apps.map { MicrophoneUser(app: $0, runsOutput: true) }
}

/// One sentence of 30 words: enough speech for a summary.
private let longSentence = words(1 ... 30) + "."

private func words(_ numbers: ClosedRange<Int>) -> String {
    numbers.map { "word\($0)" }.joined(separator: " ")
}

/// The release line is at 0:45.
private let releaseLines: [(MeetingTrack, String)] = [
    (.you, "Morning everyone, thanks for joining the call today."),
    (.them, "The design review moved to Monday afternoon this week."),
    (.you, "We ship the Android release on Thursday."),
    (.them, "Priya owns the pricing page copy for the launch."),
    (.you, "Legal still has to approve the pricing copy first."),
    (.them, "Let us meet again next week at the same time."),
]

@MainActor
final class MeetingFlowTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: MeetingStore!
    private var you: PushSource!
    private var them: PushSource!
    /// Replaces `you` as the "You" source of the next recordings.
    private var youSource: MeetingAudioSource?
    private var host: FakeHost!
    private var engine: WordEngine!
    private var transcriptEngine: WordEngine!
    private var transcriptEngineError: Error?
    private var summaryModel: GatedSummaryModel!
    private var hostedSummaryModel: GatedSummaryModel!
    /// Set by `useAPIEndpoint`, in place of `hostedSummaryModel`.
    private var apiSummaryModel: APIEndpointMeetingSummaryModel?
    @Locked private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var freeBytes: Int64 = 10_000_000_000
    private var callOnSpeakers = false
    private var microphone: FakeMicrophoneUsers!
    private var calendar: FakeCalendar!
    private var reminders: FakeReminders!
    private var openedLinks: [URL] = []
    /// False: no app opens a link.
    private var opensLinks = true
    private var copiedTexts: [String] = []
    private var analytics: SpyAnalytics!
    @Locked private var uptime: TimeInterval = 1000
    private var screenLocked = false
    private var cardDurations = MeetingCallCard.Durations()
    private var speechlessLimit: TimeInterval = 15 * 60
    private var summaryAvailability = MeetingSummaryAvailability.ready(.localModel)

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        suiteName = "MeetingCoordinatorTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = MeetingStore(rootDirectory: root.appendingPathComponent("meetings", isDirectory: true))
        you = PushSource()
        them = PushSource()
        host = FakeHost()
        engine = WordEngine(words: [0.3: longSentence, 0.5: "Them speaks here."])
        transcriptEngine = WordEngine(words: [0.3: longSentence, 0.5: "Them speaks here."])
        summaryModel = GatedSummaryModel()
        hostedSummaryModel = GatedSummaryModel(readsWholeTranscript: true)
        microphone = FakeMicrophoneUsers()
        calendar = FakeCalendar()
        reminders = FakeReminders()
        analytics = SpyAnalytics()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func makeCoordinator() -> MeetingCoordinator {
        let environment = MeetingEnvironment(
            canRecordCallAudio: true,
            makeSources: { [unowned self] _ in [.you: youSource ?? you, .them: them] },
            freeDiskBytes: { [unowned self] in freeBytes },
            callPlaysOnSpeakers: { [unowned self] in callOnSpeakers },
            makeMicrophoneUsers: { [unowned self] in microphone },
            makeCalendar: { [unowned self] in calendar },
            makeReminders: { [unowned self] in reminders },
            openURL: { [unowned self] in
                openedLinks.append($0)
                return opensLinks
            },
            copyText: { [unowned self] in copiedTexts.append($0) },
            now: { [unowned self] in clock },
            uptime: { [unowned self] in uptime },
            liveCheckInterval: .milliseconds(20),
            screenIsLocked: { [unowned self] in screenLocked },
            screenLockCheckInterval: .milliseconds(20),
            speechlessLimit: speechlessLimit,
            makeSpeechDetector: { LoudSpeechDetector() },
            callCardDurations: cardDurations,
            markdownCopyDelay: .zero,
            makePlayer: { _ in SilentMeetingAudioPlayer(duration: 3) }
        )
        let coordinator = MeetingCoordinator(
            store: store,
            templates: MeetingTemplateStore(fileURL: root.appendingPathComponent("templates.json")),
            settingsStore: MeetingSettingsStore(userDefaults: defaults),
            engine: engine,
            makeTranscriptEngine: { [unowned self] _ in
                if let transcriptEngineError {
                    throw transcriptEngineError
                }
                return transcriptEngine
            },
            environment: environment,
            summaryAvailability: { [unowned self] choice in choice == .automatic ? summaryAvailability : .ready(.apiEndpoint) },
            makeSummaryModel: { [unowned self] engine in engine.isOnDevice ? summaryModel : apiSummaryModel ?? hostedSummaryModel },
            analytics: analytics
        )
        coordinator.host = host
        return coordinator
    }

    func testAMeetingEndsWithItsSummary() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)

        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }

        XCTAssertTrue(finished)
        XCTAssertEqual(coordinator.record(id)?.title, "Release plan")
        let summary = try await store.savedSummary(of: id)
        let audioLeft = !store.audioTracks(of: id).isEmpty
        let segments = try await store.savedSegments(of: id)
        XCTAssertEqual(summary, "## Overview\nThe team agreed to ship on Friday.\n\n## Decisions\n- Ship on Friday")
        XCTAssertFalse(audioLeft, "the audio goes once the transcript is final")
        XCTAssertEqual(segments.map(\.text), [longSentence])
        XCTAssertGreaterThanOrEqual(host.idleCount, 1, "Magic Format can warm its prompt after the summary")
        XCTAssertEqual(
            analytics.trackedEvents.map(\.name),
            ["meeting_started", "meeting_ended", "meeting_live_transcript", "meeting_transcribed", "meeting_summarized"]
        )
        XCTAssertEqual(event("meeting_ended")?["tracks"], .label("you_them"))
        XCTAssertEqual(event("meeting_transcribed")?["outcome"], .label("done"))
        XCTAssertEqual(event("meeting_transcribed")?["segments"], .int(1))
        XCTAssertEqual(event("meeting_summarized")?["parts"], .int(1))
        XCTAssertEqual(event("meeting_summarized")?["provider"], .label("local_model"))
    }

    func testADictationSilencesTheMicrophoneTrackAndTheTranscriptWaitsForIt() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)

        coordinator.dictationChanged(active: true)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        coordinator.dictationCaptureEnded()
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        let stopping = Task { await coordinator.stop() }
        let progressShown = await waitUntil { coordinator.transcriptPasses[id]?.progress != nil }
        try await Task.sleep(for: .milliseconds(200))
        let decodesDuringDictation = await engine.calls
        coordinator.dictationChanged(active: false)
        await stopping.value
        let segments = try await store.savedSegments(of: id)
        let warmUps = await engine.warmUps

        XCTAssertTrue(progressShown, "the page shows the progress while the transcript waits")
        XCTAssertEqual(decodesDuringDictation, 0)
        XCTAssertEqual(warmUps, 0, "the meeting decodes on the dictation engine, so it stays warm")
        XCTAssertEqual(segments.map(\.track), [.them, .you], "the dictated words are not meeting talk; talk after the capture ends is")
        XCTAssertNil(coordinator.transcriptPasses[id])
    }

    func testMuteMicrophoneSilencesYouUntilTheUserOrTheStopEndsItAndADictationKeepsIt() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)

        clock += 3
        coordinator.setMicrophoneMuted(true)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        coordinator.dictationChanged(active: true)
        coordinator.dictationCaptureEnded()
        coordinator.dictationChanged(active: false)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        let mutedAfterTheDictation = coordinator.live?.microphoneMuted
        clock += 6
        coordinator.setMicrophoneMuted(false)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        clock += 3
        coordinator.setMicrophoneMuted(true)
        clock += 1
        await coordinator.stop()
        let record = try XCTUnwrap(coordinator.record(id))
        let lines = try await MeetingTranscriptLine.lines(of: coordinator.transcript(of: id), in: record)

        XCTAssertEqual(mutedAfterTheDictation, true, "the end of a dictation keeps the mute")
        XCTAssertEqual(
            record.microphoneSilences.map { [$0.start, $0.end] },
            [[3 * rate, 9 * rate], [12 * rate, 13 * rate]],
            "the stop ends the mute"
        )
        XCTAssertEqual(
            lines.map(\.text),
            ["Them speaks here.", "Microphone muted", longSentence, "Microphone muted"],
            "only the talk after the mute ended is in the transcript"
        )
    }

    func testADictationShowsAsOneLineWithItsLengthUnlessTheMicrophoneIsMuted() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)

        them.push(tone(2.5, level: 0.5) + silence(0.5))
        clock += 2
        coordinator.dictationChanged(active: true)
        clock += 14
        coordinator.dictationCaptureEnded()
        clock += 1
        coordinator.dictationChanged(active: false)
        coordinator.setMicrophoneMuted(true)
        coordinator.dictationChanged(active: true)
        clock += 5
        coordinator.setMicrophoneMuted(false)
        clock += 2
        coordinator.dictationChanged(active: false)
        clock += 1
        coordinator.dictationChanged(active: true)
        clock += 3
        // The transcript waits for the dictation, so it ends after the stop.
        let stopping = Task { await coordinator.stop() }
        let stopped = await waitUntil { coordinator.live == nil }
        coordinator.dictationChanged(active: false)
        await stopping.value
        let record = try XCTUnwrap(coordinator.record(id))
        let lines = try await MeetingTranscriptLine.lines(of: coordinator.transcript(of: id), in: record)

        XCTAssertTrue(stopped)
        XCTAssertEqual(
            lines.map { "\($0.time) \($0.text)" },
            ["00:00 Them speaks here.", "00:02 Dictation, 14 s", "00:17 Microphone muted", "00:22 Dictation, 2 s", "00:25 Dictation, 3 s"],
            "a dictation during a mute adds no line until the unmute; a stop ends the dictation that captures"
        )
    }

    func testAMeetingShowsItsLinesWhileItRecordsAndStopDecodesOnlyTheRest() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        var snapshots: [[MeetingSegment]] = []
        func shows(_ count: Int) async -> Bool {
            await waitUntil {
                if snapshots.last != session.transcript.lines {
                    snapshots.append(session.transcript.lines)
                }
                return session.transcript.lines.count == count
            }
        }

        push(you: tone(2.5, level: 0.3) + silence(4), them: silence(6))
        let youShown = await shows(1)
        them.push(tone(2.5, level: 0.5) + silence(9.5))
        you.push(silence(6))
        let themShown = await shows(2)
        let shownToTheEndOfYou = await waitUntil { session.transcript.completeThrough == 25 * rate / 2 }
        let shown = session.transcript
        let decodesDuringTheCall = await engine.calls
        coordinator.liveTranscriptShown()
        await coordinator.stop()
        let decodesAfterStop = await engine.calls
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(youShown)
        XCTAssertTrue(themShown)
        XCTAssertEqual(shown.lines.map(\.track), [.you, .them])
        XCTAssertTrue(shownToTheEndOfYou, "the You track has its audio up to 12.5 s, the Them track more")
        for (earlier, later) in zip(snapshots, snapshots.dropFirst()) {
            XCTAssertTrue(later.starts(with: earlier), "a shown line never changes, moves or goes")
        }
        XCTAssertEqual(decodesDuringTheCall, 2)
        XCTAssertEqual(decodesAfterStop, 2, "the lines of the call are stored; the rest of the audio is silence")
        XCTAssertEqual(final.map(\.text), [longSentence, "Them speaks here."])
        XCTAssertEqual(event("meeting_live_transcript"), [
            "outcome": .label("live"),
            "asr_model": .label("parakeetv3"),
            "segments": .int(2),
            "viewed": .bool(true),
            "interrupts": .int(0),
        ])
    }

    func testAReplyShowsBetweenTheWordsBeforeItAndAfterItWithItsOwnTime() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        // A short reply directly after the last word before the pause.
        push(
            you: tone(2.5, level: 0.3) + silence(2.5) + tone(2.5, level: 0.3) + silence(4.5),
            them: silence(2.5) + tone(0.3, level: 0.5) + silence(9.2)
        )
        let shown = await waitUntil { session.transcript.lines.count == 3 }
        let shownDuringTheCall = session.transcript.lines
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(shown)
        XCTAssertEqual(shownDuringTheCall.map(\.track), [.you, .them, .you])
        XCTAssertEqual(shownDuringTheCall.map(\.audioStart), [0, 5 * rate / 2, 5 * rate], "a line has the time of its first sound")
        XCTAssertEqual(shownDuringTheCall.map(\.text), [words(1 ... 16), "Them speaks here.", words(17 ... 30) + "."])
        XCTAssertEqual(final, shownDuringTheCall)
    }

    func testANoiseOfTheOtherSideInAPauseDividesNoLine() async throws {
        let sentence = "我们今天开会，明天发布。"
        engine = WordEngine(words: [0.3: sentence])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        push(you: tone(2.5, level: 0.3) + silence(2.5) + tone(2.5, level: 0.3) + silence(4.5), them: silence(3))
        let youDecoded = await waitUntil { await self.engine.calls == 1 }
        await engine.close()
        them.push(tone(1, level: 0.1) + silence(8))
        let noiseWaits = await waitUntil { await self.engine.waiting }
        let shownBeforeTheNoiseIsDecoded = session.transcript.lines
        await engine.open()
        let shown = await waitUntil { !session.transcript.lines.isEmpty }
        let shownDuringTheCall = session.transcript.lines
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(youDecoded)
        XCTAssertTrue(noiseWaits)
        XCTAssertEqual(shownBeforeTheNoiseIsDecoded, [], "the noise can still be a reply")
        XCTAssertTrue(shown)
        XCTAssertEqual(shownDuringTheCall.map(\.text), [sentence], "with no space that the model did not write")
        XCTAssertEqual(final, shownDuringTheCall)
    }

    func testLinesShowWhileATrackIsFailedAndWhenItComesBack() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        func shows(_ starts: [Double]) async -> Bool {
            await waitUntil { session.transcript.lines.map { Double($0.audioStart) / Double(rate) } == starts }
        }

        them.onEvent?(.failed("The call audio stopped."))
        you.push(silence(5.5) + tone(0.2, level: 0.3) + silence(0.3) + tone(4, level: 0.3))
        let shownBeforeTheEndOfTheNextWords = await shows([5.5])
        you.push(silence(3))
        let nextWordsShown = await shows([5.5, 6])

        // Its first words start 0.5 s before the end of the "You" audio.
        uptime += 18.5
        coordinator.restartCallAudio()
        them.push(tone(0.5, level: 0.5) + silence(5.5))
        let returnShown = await shows([5.5, 6, 12.5])

        you.push(silence(5) + tone(0.5, level: 0.3))
        them.onEvent?(.failed("The call audio stopped."))
        you.onEvent?(.failed("The microphone stopped."))
        let lastWordsShown = await shows([5.5, 6, 12.5, 18])
        uptime += 2.5
        them.push(silence(0.1))
        you.push(silence(0.1))
        uptime += 6
        them.push(silence(6))
        you.push(tone(0.5, level: 0.3) + silence(5.5))
        let bothReturned = await shows([5.5, 6, 12.5, 18, 21])
        await coordinator.stop()

        XCTAssertTrue(shownBeforeTheEndOfTheNextWords)
        XCTAssertTrue(nextWordsShown)
        XCTAssertTrue(returnShown, "the call track comes back with a line before the end of the You track")
        XCTAssertTrue(lastWordsShown, "a line does not wait for the return of a track that gave audio after it")
        XCTAssertTrue(bothReturned)
    }

    func testTheFinalPassKeepsAReplyInItsPlaceAndANoiseDividesNoLine() async throws {
        transcriptEngineError = MeetingTranscriptModelError.notDownloaded("Cohere Transcribe")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.transcriptModel = .cohereTranscribe2 }
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        let failed = await waitUntil { session.transcriptFailure != nil }

        transcriptEngineError = nil
        // "Them" replies in the first pause of "You", and rustles in the last.
        them.push(silence(3) + tone(1.5, level: 0.5) + silence(6) + tone(1, level: 0.1) + silence(6.5))
        you.push(tone(2.5, level: 0.3) + silence(2.5) + tone(2.5, level: 0.3) + silence(1) + tone(1.5, level: 0.3) + silence(2) + tone(2.5, level: 0.3) + silence(3.5))
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(failed, "no line is decoded during the call")
        XCTAssertEqual(final.map(\.track), [.you, .them, .you, .you])
        XCTAssertEqual(final.map(\.audioStart), [0, 3 * rate, 5 * rate, 17 * rate / 2])
        XCTAssertEqual(final.map(\.text), [words(1 ... 16), "Them speaks here.", words(17 ... 30) + ".", longSentence])
    }

    func testOnSpeakersAnEchoOfTheCallNeverShowsDuringTheCall() async throws {
        callOnSpeakers = true
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        push(you: tone(4.5, level: 0.5) + silence(1.5), them: tone(2.5, level: 0.5) + silence(3.5))
        let bothDecoded = await waitUntil { await self.engine.calls == 2 }
        try await Task.sleep(for: .milliseconds(50))
        let shownBeforeTheCallTrackMovesOn = session.transcript.lines
        them.push(silence(6))
        let released = await waitUntil { !session.transcript.lines.isEmpty }
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(bothDecoded)
        XCTAssertEqual(shownBeforeTheCallTrackMovesOn, [], "the You line waits for the call lines near it")
        XCTAssertTrue(released)
        XCTAssertEqual(session.transcript.lines.map(\.track), [.them], "the microphone heard the call: its line never shows")
        XCTAssertEqual(final.map(\.track), [.them])
    }

    func testWhenTheCallMovesToSpeakersAReplyAfterTheEchoKeepsItsLine() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        you.push(silence(6))
        them.push(silence(6))
        callOnSpeakers = true
        let onSpeakers = await waitUntil { await self.store.record(session.id)?.callPlayedOnSpeakers == true }
        try await Task.sleep(for: .milliseconds(50))

        them.push(tone(2.5, level: 0.5) + silence(9.5))
        you.push(tone(2.5, level: 0.5) + silence(0.5) + tone(2.5, level: 0.3) + silence(0.5))
        let shown = await waitUntil { session.transcript.lines.count == 2 }
        let shownDuringTheCall = session.transcript.lines.map(\.text)
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(onSpeakers)
        XCTAssertTrue(shown)
        XCTAssertEqual(shownDuringTheCall, ["Them speaks here.", longSentence], "the echo goes, the reply after it stays")
        XCTAssertEqual(final.map(\.text), ["Them speaks here.", longSentence])
    }

    func testOnSpeakersTheFinalPassKeepsAReplyAfterTheEcho() async throws {
        callOnSpeakers = true
        transcriptEngineError = MeetingTranscriptModelError.notDownloaded("Cohere Transcribe")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.transcriptModel = .cohereTranscribe2 }
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        let failed = await waitUntil { session.transcriptFailure != nil }

        transcriptEngineError = nil
        them.push(tone(2.5, level: 0.5) + silence(3.5))
        you.push(tone(2.5, level: 0.5) + silence(0.5) + tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(failed, "no line is decoded during the call")
        XCTAssertEqual(final.map(\.text), ["Them speaks here.", longSentence], "the echo goes, the reply after it stays")
    }

    func testOnSpeakersAReplyInOnePieceWithTheEchoKeepsItsLine() async throws {
        callOnSpeakers = true
        engine = WordEngine(words: [0.5: "Them speaks here.", 0.8: "Them speaks here. The reply has its own words."])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        push(you: tone(1, level: 0.8) + silence(0.6) + tone(2, level: 0.8) + silence(8.4), them: tone(1, level: 0.5) + silence(11))
        let shown = await waitUntil { session.transcript.lines.count == 2 }
        let shownDuringTheCall = session.transcript.lines
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(shown)
        XCTAssertEqual(shownDuringTheCall.map(\.text), ["Them speaks here.", "The reply has its own words."])
        XCTAssertEqual(final, shownDuringTheCall)
    }

    func testOnSpeakersALineThatTheCallRepeatsLaterStaysAfterTheStop() async throws {
        callOnSpeakers = true
        engine = WordEngine(words: [0.5: "Them speaks here.", 0.8: "Them speaks here. OK."])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        // The call starts more than the echo window after the first sentence
        // ends, and less than that after "OK." ends.
        push(you: tone(1.2, level: 0.8) + silence(0.6) + tone(0.3, level: 0.8) + silence(9.9), them: silence(3))
        them.push(silence(0.5) + tone(1, level: 0.5) + silence(7.5))
        let shown = await waitUntil { session.transcript.lines.count == 2 }
        let shownDuringTheCall = session.transcript.lines
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(shown)
        XCTAssertEqual(shownDuringTheCall.map(\.text), ["Them speaks here. OK.", "Them speaks here."])
        XCTAssertEqual(final, shownDuringTheCall)
    }

    func testOnSpeakersALineBeforeAPauseWaitsForTheCallAfterThePause() async throws {
        try await assertAnEchoNeverShows(
            whenTheTracksStop: { await $0.pause() },
            andComeBack: {
                self.uptime += 60
                try await $0.resume()
                // The microphone comes back first.
                self.uptime += 0.1
                self.you.push(silence(0.1))
            }
        )
    }

    func testOnSpeakersALineWaitsForTheCallWhenBothTracksFailAndComeBack() async throws {
        try await assertAnEchoNeverShows(
            whenTheTracksStop: { _ in
                self.them.onEvent?(.failed("The call audio stopped."))
                self.you.onEvent?(.failed("The microphone stopped."))
            },
            andComeBack: { _ in self.uptime += 1 }
        )
    }

    /// The microphone hears a line of the call right before both tracks stop,
    /// and the call track gets that line only after they come back.
    private func assertAnEchoNeverShows(
        whenTheTracksStop stop: (MeetingCoordinator) async -> Void,
        andComeBack comeBack: (MeetingCoordinator) async throws -> Void
    ) async throws {
        callOnSpeakers = true
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        push(you: silence(8) + tone(2, level: 0.5), them: silence(9.9))
        uptime += 10
        await stop(coordinator)
        let saved = await waitUntil { await self.store.readSegments(of: session.id)?.count == 1 }
        try await comeBack(coordinator)

        uptime += 8
        them.push(tone(2, level: 0.5) + silence(6.2))
        you.push(silence(8))
        let shown = await waitUntil { !session.transcript.lines.isEmpty }
        let shownDuringTheCall = session.transcript.lines
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(saved)
        XCTAssertTrue(shown)
        XCTAssertEqual(shownDuringTheCall.map(\.track), [.them], "the You line repeats the call, so it never shows")
        XCTAssertEqual(final, shownDuringTheCall)
    }

    func testFinishTranscriptWritesEachWordOnceAfterACrashCutTheLastSavedRow() async throws {
        let first = makeCoordinator()
        first.speechModelChanged(.parakeetV3)
        try await first.startMeeting(source: .manual)
        let session = try XCTUnwrap(first.live)
        you.push(silence(0.1))
        them.push(silence(3) + tone(1, level: 0.5) + silence(8))
        let themSaved = await waitUntil { await self.store.readSegments(of: session.id)?.count == 1 }
        you.push(tone(2.5, level: 0.3) + silence(2.5) + tone(2.5, level: 0.3) + silence(4.5))
        let shown = await waitUntil { session.transcript.lines.count == 3 }
        let shownDuringTheCall = session.transcript.lines.map(\.text)

        await first.stopForQuit()
        let file = store.folder(for: session.id).appendingPathComponent("segments.jsonl")
        try Data(contentsOf: file).dropLast(20).write(to: file)
        let next = makeCoordinator()
        next.speechModelChanged(.parakeetV3)
        await next.start()
        next.finishTranscript(session.id)
        let finished = await waitUntil { next.record(session.id)?.status == .done }
        let final = try await next.transcript(of: session.id)

        XCTAssertTrue(themSaved)
        XCTAssertTrue(shown)
        XCTAssertEqual(shownDuringTheCall, [words(1 ... 16), "Them speaks here.", words(17 ... 30) + "."])
        XCTAssertTrue(finished)
        XCTAssertEqual(final.map(\.text), shownDuringTheCall)
    }

    func testAQuitKeepsTheLinesOfTheCallAndFinishTranscriptDecodesOnlyTheRest() async throws {
        let first = makeCoordinator()
        first.speechModelChanged(.parakeetV3)
        try await first.startMeeting(source: .manual)
        let session = try XCTUnwrap(first.live)
        you.push(tone(2.5, level: 0.3) + silence(3.5))
        them.push(silence(6))
        let shown = await waitUntil { session.transcript.lines.count == 1 }

        await first.stopForQuit()
        let sentAtQuit = event("meeting_live_transcript")
        let next = makeCoordinator()
        next.speechModelChanged(.parakeetV3)
        await next.start()
        let status = next.record(session.id)?.status
        let row = try await next.listText(for: session.id).snippet(for: XCTUnwrap(status))
        next.finishTranscript(session.id)
        let finished = await waitUntil { next.record(session.id)?.status == .done }
        let segments = try await store.savedSegments(of: session.id)
        let decodes = await engine.calls

        XCTAssertTrue(shown)
        XCTAssertEqual(status, .notTranscribed)
        XCTAssertEqual(row, longSentence, "the list row shows the first saved line")
        XCTAssertTrue(finished)
        XCTAssertEqual(segments.map(\.text), [longSentence])
        XCTAssertEqual(decodes, 1, "Finish Transcript starts after the stored line")
        XCTAssertEqual(sentAtQuit?["outcome"], .label("live"))
        XCTAssertEqual(sentAtQuit?["segments"], .int(1))
    }

    func testATranscriptModelThatDoesNotLoadSaysWhyAndStopTriesItAgain() async throws {
        transcriptEngineError = MeetingTranscriptModelError.notDownloaded("Cohere Transcribe")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.transcriptModel = .cohereTranscribe2 }
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        let failed = await waitUntil { session.transcriptFailure != nil }

        transcriptEngineError = nil
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        them.push(silence(3))
        await coordinator.stop()
        let segments = try await store.savedSegments(of: session.id)
        let dictationEngineDecodes = await engine.calls

        XCTAssertTrue(failed)
        XCTAssertEqual(session.transcriptFailure, "Cohere Transcribe is not downloaded. Download it in Settings, or choose another transcript model.")
        XCTAssertEqual(event("meeting_live_transcript")?["outcome"], .label("failed"))
        XCTAssertEqual(event("meeting_live_transcript")?["asr_model"], .label("coheretranscribe2"))
        XCTAssertEqual(event("meeting_live_transcript")?["viewed"], .bool(false))
        XCTAssertEqual(segments.map(\.text), [longSentence], "the stop loads the transcript model again")
        XCTAssertEqual(dictationEngineDecodes, 0)
    }

    func testAMeetingStoppedWhileAnEarlierTranscriptRunsGetsItsTranscriptAfterIt() async throws {
        let earlier = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 0)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.dictationChanged(active: true)
        coordinator.finishTranscript(earlier.id)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        them.push(tone(2.5, level: 0.5) + silence(0.5))

        let stopping = Task { await coordinator.stop() }
        let waits = await waitUntil { coordinator.transcriptPasses[id]?.waiting == true }
        coordinator.dictationChanged(active: false)
        await stopping.value
        let segments = try await store.savedSegments(of: id)
        let earlierDone = await waitUntil { coordinator.record(earlier.id)?.status == .done }

        XCTAssertTrue(waits, "the stopped meeting waits for the earlier transcript")
        XCTAssertEqual(event("meeting_live_transcript")?["outcome"], .label("waited"))
        XCTAssertTrue(earlierDone)
        XCTAssertEqual(segments.map(\.text), ["Them speaks here."])
    }

    func testADictationWarmsTheDictationEngineWhileAChosenTranscriptModelIsLoaded() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.transcriptModel = .cohereTranscribe2 }
        try await coordinator.startMeeting(source: .manual)
        them.push(tone(2.5, level: 0.5) + silence(3.5))
        you.push(silence(6))
        let transcriptModelDecodes = await waitUntil { await self.transcriptEngine.calls == 1 }

        coordinator.dictationChanged(active: true)
        let warmed = await waitUntil { await self.engine.warmUps == 1 }
        coordinator.dictationChanged(active: false)
        await coordinator.stop()
        coordinator.dictationChanged(active: true)
        coordinator.dictationChanged(active: false)
        try await Task.sleep(for: .milliseconds(50))
        let warmUps = await engine.warmUps
        let dictationEngineDecodes = await engine.calls

        XCTAssertTrue(transcriptModelDecodes)
        XCTAssertTrue(warmed)
        XCTAssertEqual(warmUps, 1, "after the transcript, the transcript model is unloaded")
        XCTAssertEqual(dictationEngineDecodes, 0)
    }

    func testADictationStopsTheMeetingChunkInFlightAndTheChunkDecodesAfterIt() async throws {
        await engine.close()
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        them.push(tone(2.5, level: 0.5) + silence(3.5))
        you.push(silence(6))

        let dictations = MeetingTranscriber.maximumAttempts + 1
        for dictation in 1 ... dictations {
            let decoding = await waitUntil { await self.engine.waiting }
            coordinator.dictationChanged(active: true)
            let stopped = await waitUntil { await self.engine.canceled == dictation }
            coordinator.dictationChanged(active: false)
            XCTAssertTrue(decoding && stopped, "dictation \(dictation) stops the chunk in flight")
        }
        await engine.open()
        let shown = await waitUntil { session.transcript.lines.count == 1 }
        await coordinator.stop()
        let decodes = await engine.calls
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(shown, "an interrupt is not one of the chunk's attempts")
        XCTAssertEqual(event("meeting_live_transcript")?["interrupts"], .int(dictations))
        XCTAssertEqual(event("meeting_live_transcript")?["segments"], .int(1))
        XCTAssertEqual(decodes, dictations + 1, "the chunk decodes once after the dictations, and Stop decodes only the rest")
        XCTAssertEqual(final.map(\.text), ["Them speaks here."])
    }

    func testADictationStopsTheSummaryAndItRunsAgainAfterwards() async throws {
        await summaryModel.close()
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        _ = await waitUntil { await self.summaryModel.waiting }

        coordinator.dictationChanged(active: true)
        let stopped = await waitUntil { await !self.summaryModel.waiting }
        await summaryModel.open()
        coordinator.dictationChanged(active: false)
        let finished = await waitUntil { coordinator.record(id)?.status == .done }

        XCTAssertTrue(stopped)
        XCTAssertTrue(finished)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.part(number: 1, count: 1), .part(number: 1, count: 1), .overview], "the stopped request runs again")
    }

    // MARK: - Ask

    func testAnAskShowsACitedAnswerThatLeadsToItsLine() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let saved = try XCTUnwrap(coordinator.asks.answers[meeting.id])
        let segments = try await coordinator.transcript(of: meeting.id)
        let sentence = try XCTUnwrap(saved.answer.sentences.first)
        XCTAssertEqual(saved.answer.sentences.count, 1)
        XCTAssertEqual(sentence.text, "We ship the Android release on Thursday.")
        XCTAssertEqual(sentence.cite?.seconds, 45)
        XCTAssertEqual(sentence.cite?.segment(in: segments)?.text, "We ship the Android release on Thursday.", "the time leads to its line")
        XCTAssertEqual(saved.answer.plainText, "We ship the Android release on Thursday (00:45).")
        XCTAssertNil(coordinator.asks.working)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        XCTAssertEqual(kinds, [.answer])
        XCTAssertTrue(inputs.last?.contains("Question: When do we ship the Android release?") == true)
        XCTAssertTrue(inputs.last?.contains("[00:45] User: We ship the Android release on Thursday.") == true)
        XCTAssertTrue(inputs.last?.contains("[01:30] Others: Let us meet again next week at the same time.") == true, "the model reads the whole transcript")
        await coordinator.textSaves.finish(meeting.id)
        let stored = await store.answer(of: meeting.id)
        XCTAssertEqual(stored, saved, "the page shows the answer again when it opens")
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("answered"))
        XCTAssertEqual(event("meeting_asked")?["provider"], .label("local_model"))
    }

    func testAQuestionThatSharesNoWordWithTheMeetingShowsWhatTheModelAnswers() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: [
            """
            The Android release was the subject:
            - The team ships it on Thursday [00:45].
            - Everyone sounded happy.
            This meeting does not say.
            """,
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What was it about?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let sentences = try XCTUnwrap(coordinator.asks.answers[meeting.id]).answer.sentences
        XCTAssertEqual(
            sentences.map(\.text),
            ["The Android release was the subject:", "The team ships it on Thursday.", "Everyone sounded happy."],
            "a refusal after the facts goes"
        )
        XCTAssertEqual(sentences.map(\.cite?.seconds), [nil, 45, nil], "a line before a list, and a sentence that no line supports, show with no time")
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("answered"))
    }

    func testAnAskAboutALongMeetingReadsTheLinesOfTheQuestion() async throws {
        let release = "We ship the Android release on Thursday."
        let meeting = try await transcribedMeeting(Self.longTalk(242, saying: release, at: 20))
        await summaryModel.answerQuestions(with: ["You ship the Android release on Thursday [05:00]. Marta approved it [30:00]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        XCTAssertEqual(kinds, [.searchWords, .answer])
        let input = try XCTUnwrap(inputs.last)
        XCTAssertTrue(input.contains("[05:00] User: \(release)"))
        XCTAssertLessThan(Self.points(in: input).count, 20, "a small model misses one line in a long text")
        XCTAssertEqual(
            coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.cite?.seconds),
            [300, nil],
            "no time leads to a line that the model did not read"
        )
    }

    func testABroadQuestionAboutALongMeetingReadsTheWholeTranscriptWhenItFits() async throws {
        summaryModel = GatedSummaryModel(contextTokens: 16_384)
        let release = "We ship the Android release on Thursday."
        let meeting = try await transcribedMeeting(Self.longTalk(500, saying: release, at: 20))
        await summaryModel.answerQuestions(with: ["You ship the Android release on Thursday [05:00].", "You ship the Android release on Thursday [05:00]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide so far?", about: meeting.id, in: coordinator)
        let broad = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }
        XCTAssertTrue(broad)
        let broadKinds = await summaryModel.kinds
        let broadInputs = await summaryModel.inputs
        let broadInput = try XCTUnwrap(broadInputs.last)
        XCTAssertEqual(broadKinds, [.answer], "a question with no subject has no search words")
        XCTAssertEqual(Self.points(in: broadInput).count, 499, "the model reads every line of the meeting")
        XCTAssertTrue(broadInput.contains("[05:00] User: \(release)"))

        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        let subject = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id]?.request == .question("When do we ship the Android release?") }
        XCTAssertTrue(subject)
        let subjectKinds = await summaryModel.kinds
        let subjectInputs = await summaryModel.inputs
        let subjectInput = try XCTUnwrap(subjectInputs.last)
        XCTAssertEqual(subjectKinds, [.answer, .searchWords, .answer])
        XCTAssertTrue(subjectInput.contains("[05:00] User: \(release)"))
        XCTAssertLessThan(Self.points(in: subjectInput).count, 20, "a question about a subject reads its lines")
    }

    func testAQuestionAboutThePeopleOfAGroupCallGivesTheUserANameAndTheAnswerSaysYou() async throws {
        let notes = "I will send the release notes on Thursday."
        let call: [(MeetingTrack, String)] = [(.you, notes), (.them, "Please ask Marta about the Android build.")]
        let lena = MeetingAttendee(name: "Lena Morris", email: nil, isMe: false)
        let cases: [(question: String, asked: String, lines: [(MeetingTrack, String)], invited: [MeetingAttendee], replies: [String], label: String, sentences: [String])] = [
            (
                "What do I have to do?", "What does Alex have to do?", call, [],
                ["Alex sends the release notes on Thursday [00:15].\n- Alex also needs to ask Marta about the Android build [00:30]."],
                "Alex", ["You send the release notes on Thursday.", "You also need to ask Marta about the Android build."]
            ),
            (
                "what do i have to do", "what does Robin have to do", call + [(.them, "Alexandra has the build.")], [],
                ["Robin sends the release notes on Thursday [00:15]."],
                "Robin", ["You send the release notes on Thursday."]
            ),
            (
                "What do they want?", "What do Others want?", call, [],
                ["Others want Alex to ask Marta about the Android build [00:30]."],
                "Alex", ["They want you to ask Marta about the Android build."]
            ),
            (
                "my todos", "Alex's todos", call, [],
                ["Alex: Builds with Marta, if Others agree [00:30]."],
                "Alex", ["You: Builds with Marta, if they agree."]
            ),
            (
                "Which tasks are mine?", "Which tasks are Alex's?", call, [],
                ["Alex's task is to send the release notes [00:15]."],
                "Alex", ["Your task is to send the release notes."]
            ),
            (
                "What do I have to do?", "What does Alex have to do?", call, [],
                ["This meeting does not say.", "Line: \(notes) [00:15]\nAnswer: Alex has to send the release notes [00:15]."],
                "Alex", ["You have to send the release notes."]
            ),
            (
                "What's next for me?", "What's next for Alex?", call, [],
                ["The next step for Alex is the Android build [00:30]. Two tasks are for Alex:\n- Discuss the Android build with Marta [00:30].\n- Alex submits the release notes on Thursday [00:15]."],
                "Alex", ["The next step for you is the Android build.", "Two tasks are for you:", "Discuss the Android build with Marta.", "You submit the release notes on Thursday."]
            ),
            (
                "Tell me what I have to do.", "Tell Alex what Alex has to do.", call, [],
                ["Alex sends the release notes on Thursday [00:15]."],
                "Alex", ["You send the release notes on Thursday."]
            ),
            (
                "Tell me who asks Marta.", "Tell Alex who asks Marta.", call, [],
                ["Others asks Alex about the Android build [00:30], and Alex asks Marta so Others can start [00:30]. Alex emails Others about the Android build [00:30]."],
                "Alex", ["They ask you about the Android build, and you ask Marta so they can start.", "You email them about the Android build."]
            ),
            (
                "Who did I talk to?", "Who did I talk to?", call, [],
                ["The meeting names Marta [00:30]."],
                "User", ["The meeting names Marta."]
            ),
            (
                "When do I send the release notes?", "When do I send the release notes?", call, [],
                ["You send them on Thursday [00:15]."],
                "User", ["You send them on Thursday."]
            ),
            (
                "Meeting me kya decide hua?", "Meeting me kya decide hua?", call, [],
                ["You send the release notes on Thursday [00:15]."],
                "User", ["You send the release notes on Thursday."]
            ),
            (
                "Who leads Phase I of the build?", "Who leads Phase I of the build?", call, [],
                ["Marta leads the Android build [00:30]."],
                "User", ["Marta leads the Android build."]
            ),
            (
                "Write a follow-up email.", "Write a follow-up email.", call, [],
                ["I will send the release notes on Thursday."],
                "User", ["I will send the release notes on Thursday."]
            ),
            (
                "What do I have to do?", "What do I have to do?", call, [lena],
                ["You send the release notes on Thursday [00:15]."],
                "User", ["You send the release notes on Thursday."]
            ),
        ]
        var meetings: [MeetingRecord] = []
        for item in cases {
            meetings.append(try await linkedMeeting(item.lines, attendees: item.invited))
        }
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (item, meeting) in zip(cases, meetings) {
            await summaryModel.answerQuestions(with: item.replies)
            try await ask(item.question, about: meeting.id, in: coordinator)
            let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.text), item.sentences)
            let input = await summaryModel.inputs.last
            XCTAssertTrue(input?.contains("[00:15] \(item.label): \(notes)") == true, item.asked)
            XCTAssertTrue(input?.contains("Question: \(item.asked)\n") == true, item.asked)
        }

        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        await hostedSummaryModel.answerQuestions(with: ["You send the release notes on Thursday [00:15]."])
        try await ask("What do I have to do?", about: meetings[0].id, in: coordinator)
        let asked = await waitUntil { await !self.hostedSummaryModel.inputs.isEmpty }

        XCTAssertTrue(asked)
        let input = await hostedSummaryModel.inputs.last
        XCTAssertTrue(input?.contains("[00:15] User: \(notes)") == true, "a hosted model keeps the two sides apart")
    }

    func testAnAskThatTheModelRefusesRunsOnceMoreAndShowsOnlyAnAnswerAboutTheQuestion() async throws {
        let refusal = "This meeting does not say."
        let line = "Nobody really knows who signs off on the Tallinn launch."
        let meeting = try await transcribedMeeting([(.them, line), (.you, "The office manager is on vacation until Monday.")])
        let replies: [(first: String, second: String, sentences: [String], times: [Int?])] = [
            (refusal, "Line: [00:15] Others: \(line)\nAnswer: Nobody really knows who signs off [00:15].", ["Nobody really knows who signs off."], [15]),
            (
                "The transcript does not say who approves it.",
                "Line: \(line) [00:15] Answer:\n- Nobody knows who signs off\n\nLine: The office manager is away.\nAnswer: The office manager is on vacation until Monday.",
                ["Nobody knows who signs off", "The office manager is on vacation until Monday."],
                [15, 30]
            ),
            (refusal, "Line: Answer: \(line)\nAnswer: Nobody knows who signs off.", ["Nobody knows who signs off."], [15]),
            (refusal, "Line: Tallinn: the office manager\nAnswer: The office manager.", ["The office manager."], [30]),
            (refusal, "Line: Book the large room for the offsite\nAnswer: The release approver books the large room for the offsite.", [], []),
            (refusal, "Line: Release in Tallinn\nAnswer: Release in Tallinn", [], []),
            (refusal, "Line: The office manager is on vacation until Monday.\nAnswer: Marta approves the release in Tallinn [00:30].", [], []),
            (refusal, "Line: Release sync\nAnswer: The release sync approves it.", [], []),
            (refusal, "Line: \(line) [00:15]\nAnswer: \(refusal)", [], []),
            (refusal, "Line: \(line) [00:15]\nAnswer: The transcript does not say who approves the Tallinn launch [00:15].", [], []),
            ("The transcript lines provided do not contain any information about the release approver.", "Line: \(line) [00:15]\nAnswer: Nobody knows who signs off [00:15].", ["Nobody knows who signs off."], [15]),
            (refusal, "Line: \(line)\nAnswer: Okay, the transcript lines do not contain information about the Tallinn launch [00:15].", [], []),
            (refusal, "Line: \(line)", [], []),
            ("The transcript does not say who approves it.", "Line: \(line)\nAnswer: \(refusal)", ["The transcript does not say who approves it."], [nil]),
            ("The transcript does not say who approves it, though.", "Line: \(line)\nAnswer: \(refusal)", ["The transcript does not say who approves it, though."], [nil]),
            ("The release approver is not mentioned in the provided transcript.", "Line: \(line) [00:15]\nAnswer: Nobody knows who signs off [00:15].", ["Nobody knows who signs off."], [15]),
            ("The approver was not explicitly stated in the transcript.", "Line: \(line)\nAnswer: \(refusal)", ["The approver was not explicitly stated in the transcript."], [nil]),
            ("The $1,000 budget is not mentioned in the provided transcript.", "Line: \(line)\nAnswer: \(refusal)", ["The $1,000 budget is not mentioned in the provided transcript."], [nil]),
            ("The transcript does not state the deadline, as it is not mentioned in the provided transcript.", "Line: \(line)\nAnswer: \(refusal)", ["The transcript does not state the deadline, as it is not mentioned in the provided transcript."], [nil]),
        ]
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: meeting.id)
        let notes = "## Release in Tallinn\n- Tallinn: the office manager\n- Book the large room for the offsite"

        for reply in replies {
            await summaryModel.answerQuestions(with: [reply.first, reply.second])
            XCTAssertTrue(coordinator.asks.ask(.question("Who approves the release in Tallinn?"), about: meeting, segments: segments, notes: notes))
            let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

            XCTAssertTrue(answered)
            let sentences = coordinator.asks.answers[meeting.id]?.answer.sentences
            XCTAssertEqual(sentences?.map(\.text), reply.sentences, reply.second)
            XCTAssertEqual(sentences?.map(\.cite?.seconds), reply.times, reply.second)
        }
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, replies.flatMap { _ in [.answer, .answer] })
    }

    func testARefusalInTheModelsOwnWordsOffersAskAllMeetings() async throws {
        let question = "When is the deadline?"
        let refusal = "The deadline is not mentioned in the provided transcript."
        let meeting = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        await coordinator.start()

        await summaryModel.answerQuestions(with: [refusal, "Line: [00:15] Others\nAnswer: This meeting does not say."])
        try await ask(question, about: meeting.id, in: coordinator)
        let refusedTwice = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }
        let local = coordinator.asks.answers[meeting.id]
        let localKinds = await summaryModel.kinds

        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        await hostedSummaryModel.answerQuestions(with: [refusal])
        try await ask(question, about: meeting.id, in: coordinator)
        let refused = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id]?.engine.isOnDevice == false }
        let hosted = coordinator.asks.answers[meeting.id]
        let hostedKinds = await hostedSummaryModel.kinds

        await hostedSummaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id]?.request == .question("When do we ship the Android release?") }

        XCTAssertTrue(refusedTwice)
        XCTAssertEqual(local?.answer.sentences.map(\.text), [refusal], "the page keeps the words of the model")
        XCTAssertEqual(localKinds, [.answer, .answer], "the local model gets a second request after a refusal")
        XCTAssertEqual(local?.questionForAllMeetings, question, "a local model that refuses two times")
        XCTAssertTrue(refused)
        XCTAssertEqual(hosted?.answer.sentences.map(\.text), [refusal])
        XCTAssertEqual(hostedKinds, [.answer])
        XCTAssertEqual(hosted?.questionForAllMeetings, question, "a hosted model that refuses in its own words")
        XCTAssertTrue(answered)
        XCTAssertNil(coordinator.asks.answers[meeting.id]?.questionForAllMeetings, "an answer gets no Ask All Meetings")
    }

    func testAnAskThatTheModelRefusesTwiceReadsTheOtherLinesOfTheQuestion() async throws {
        let talk = Self.longTalk(242, saying: "Falcon goes with the release.", at: 122).enumerated().map { index, line in
            index.isMultiple(of: 3) ? (line.0, line.1 + " The release.") : line
        }
        let meeting = try await transcribedMeeting(talk)
        let coordinator = makeCoordinator()
        await coordinator.start()

        let seconds: [Result<String, MeetingSummaryError>] = [
            .success("Line: Point 1.\nAnswer: This meeting does not say."),
            .success("Line: Point 1. and so on"),
            .failure(.failed(.truncated)),
        ]
        for second in seconds {
            await summaryModel.answerQuestions(with: [
                .success("This meeting does not say."),
                second,
                .success("Line: Falcon goes with the release. [30:30]\nAnswer: Falcon goes with it [30:30]."),
            ])
            try await ask("What name does the release have?", about: meeting.id, in: coordinator)
            let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.cite?.seconds), [1_830])
            let kinds = await summaryModel.kinds.suffix(4)
            XCTAssertEqual(Array(kinds), [.searchWords, .answer, .answer, .answer])
            let points = await summaryModel.inputs.suffix(3).map(Self.points)
            XCTAssertGreaterThan(points[0].count, 20)
            XCTAssertEqual(points[1], points[0])
            XCTAssertGreaterThan(points[2].count, 20)
            XCTAssertTrue(Set(points[2]).isDisjoint(with: points[0]), "the third request holds only lines that the first two did not hold")
        }
    }

    func testAnAskAboutNotesAloneRunsOnceMoreAfterARefusal() async throws {
        let meeting = try await transcribedMeeting([])
        await summaryModel.answerQuestions(with: ["This meeting does not say.", "Line: Marta owns the Tallinn launch\nAnswer: Marta owns it."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.asks.ask(.question("Who is responsible for the Tallinn launch?"), about: meeting, segments: [], notes: "- Marta owns the Tallinn launch"))
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.text), ["Marta owns it."])
    }

    func testAFailureAfterARefusalEndsTheAskWithItsCause() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: [.success("This meeting does not say."), .failure(.failed(.timeout))])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("Who owns the Android release?", about: meeting.id, in: coordinator)
        let failed = await waitUntil { coordinator.asks.failures[meeting.id]?.error == .failed(.timeout) }

        XCTAssertTrue(failed)
        XCTAssertNil(coordinator.asks.answers[meeting.id])
    }

    func testAHostedModelThatRefusesGetsNoSecondRequest() async throws {
        let question = "When do we ship the Android release?"
        let release = "We ship the Android release on Thursday."
        let short = try await transcribedMeeting()
        let tooLongForOneRequest = try await transcribedMeeting(Self.longTalk(242, saying: release, at: 20))
        let coordinator = makeCoordinator()
        await coordinator.start()
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }

        for meeting in [short, tooLongForOneRequest] {
            await hostedSummaryModel.answerQuestions(with: ["This meeting does not say.", "Line: …\nAnswer: \(release)"])
            try await ask(question, about: meeting.id, in: coordinator)
            let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences, [])
        }
        let kinds = await hostedSummaryModel.kinds
        XCTAssertEqual(kinds, [.answer, .searchWords, .answer])
    }

    func testAnAskThatFindsNoLineInALongMeetingReadsItsEnd() async throws {
        let meeting = try await transcribedMeeting(Self.longTalk(242))
        await summaryModel.answerQuestions(with: ["They end with point 242 [60:30]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("Who owns the budget?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let inputs = await summaryModel.inputs
        let input = try XCTUnwrap(inputs.last)
        XCTAssertTrue(input.contains("[60:30] Others: Point 242."), "a small model copies [1:00:30] as [100:30]")
        let points = Self.points(in: input)
        XCTAssertGreaterThan(points.count, 20)
        XCTAssertEqual(points, Array((243 - points.count) ... 242))
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences.first?.cite?.seconds, 3_630)
    }

    func testAQuestionThatLeavesNoRoomForTheTranscriptFailsBeforeAnyRequest() async throws {
        let meeting = try await transcribedMeeting(Self.longTalk(242))
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask(String(repeating: "why ", count: 2_900), about: meeting.id, in: coordinator)
        let failed = await waitUntil { coordinator.asks.failures[meeting.id] != nil }

        XCTAssertTrue(failed)
        XCTAssertEqual(coordinator.asks.failures[meeting.id]?.error, .questionTooLong)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [])
    }

    func testAskYourMeetingsCitesTheRightMeetingAndItsLineOpensIt() async throws {
        let older = try await transcribedMeeting(daysAgo: 2)
        let release = try await transcribedMeeting()
        let budget = try await transcribedMeeting([
            (.you, "The budget review moves to the second week of January."),
            (.them, "Finance wants the hiring numbers before the review."),
        ])
        await summaryModel.answerQuestions(with: [
            "- [1 00:45]: We ship the Android release on Thursday.\nThe Android release goes out on Thursday [3 00:45]. The Android release is on Thursday [00:45]. The Android release date was not specified.",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()
        // Ask All Meetings on a page that Open action items opened.
        coordinator.listScope = .openActionItems

        XCTAssertTrue(coordinator.askAllMeetings(.question("When do we ship the Android release?")))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertEqual(coordinator.listScope, .all, "the list shows the answer")
        XCTAssertTrue(answered)
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        XCTAssertEqual(answer.read, [older.id, release.id], "only the meetings with the words go to the model")
        guard case let .answer(text) = answer.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["We ship the Android release on Thursday."], "a time with no meeting of the prompt cites nothing, and a refusal is no answer")
        let cite = try XCTUnwrap(text.sentences.first?.cite)
        XCTAssertEqual(cite.meetingID, release.id, "meeting 1 is the newer one, with the same line at 00:45")
        let inputs = await summaryModel.inputs
        XCTAssertTrue(inputs.last?.contains("Meeting 1: Release sync,") == true)
        XCTAssertTrue(inputs.last?.contains("[1 00:45] User: We ship the Android release on Thursday.") == true, "each line shows the bracket that the model copies")
        XCTAssertFalse(inputs.last?.contains("budget") == true)
        XCTAssertEqual(event("meeting_asked")?["scope"], .label("all_meetings"))

        coordinator.openMeeting(at: cite)
        XCTAssertEqual(coordinator.openMeetingID, release.id)
        let revealed = coordinator.takeReveal(for: release.id)
        let segments = try await coordinator.transcript(of: release.id)
        XCTAssertEqual(revealed?.segment(in: segments)?.text, "We ship the Android release on Thursday.", "the page shows the cited line")
        XCTAssertNil(coordinator.takeReveal(for: budget.id))

        coordinator.openMeeting(at: cite)
        coordinator.openMeetingID = nil
        coordinator.openMeetingID = release.id
        XCTAssertNil(coordinator.takeReveal(for: release.id), "the page closed before its transcript showed")
    }

    func testAskYourMeetingsAnswersABroadQuestionFromTheSummariesAndTheLinesAndALinkOpensTheSummary() async throws {
        // Midday of the fourth day of the week, so 2 days ago is this week
        // and 10 days ago is not, whatever day the week starts on.
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        let lastWeek = try await transcribedMeeting(daysAgo: 10, [(.you, "We ship the Android release on Thursday, the Android release.")])
        try await store.saveSummary("## Overview\nThe team moved the Android release.", for: lastWeek.id)
        let older = try await transcribedMeeting(daysAgo: 2, [(.you, "Morning everyone, thanks for joining the call today.")])
        let standup = try await transcribedMeeting(daysAgo: 1, [(.them, "We ship the Android release on Thursday.")])
        let release = try await transcribedMeeting()
        try await store.saveSummary("## Overview\nThe team agreed to ship the Android release on Thursday.\n\n## Action items\n- [ ] Tom tests the phones.\n- [x] Priya books the lab.", for: release.id)
        try await store.saveSummary("## Overview\nThe team planned the hiring budget for January.", for: older.id)
        await summaryModel.answerQuestions(with: [
            """
            - You agreed to ship the Android release on Thursday [1]. The team ships the Android release [1].
            - You planned the hiring budget for January [2].
            - The standup also set the Android release for Thursday [3 00:15].
            - The Android release goes out on Thursday [3 3 00:15].
            - The Android release ships on Thursday [3-00:15].
            - The standup set the Android release date for Thursday [3 00:16].
            - The Android release ships on Thursday [-9223372036854775808 00:15].
            - The standup put the Android release on Thursday [3 00:15-00:20].
            """,
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What happened in my meetings this week?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        XCTAssertEqual(answer.read, [older.id, standup.id, release.id], "a meeting with no found line is read for its summary, and a meeting of last week is not read")
        guard case let .answer(text) = answer.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.summaryOf), [release.id, release.id, older.id, nil, nil, nil, nil, nil, nil], "the summaries come first, newest first")
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [nil, nil, nil, standup.id, nil, nil, nil, nil, standup.id], "a meeting with lines only is numbered after the summaries; a bad mark or a time with no line gives no link; a range links its start")
        XCTAssertEqual(text.plainText.components(separatedBy: "\n").prefix(3), [
            "- You agreed to ship the Android release on Thursday. The team ships the Android release (Summary).",
            "- You planned the hiring budget for January (Summary).",
            "- The standup also set the Android release for Thursday (00:15).",
        ], "two sentences of one item with the same source show it once")
        let inputs = await summaryModel.inputs
        let input = try XCTUnwrap(inputs.last)
        XCTAssertTrue(input.contains("Summary:\n## Overview\nThe team agreed to ship the Android release on Thursday.\n\n## Action items\n- Tom tests the phones.\n- Priya books the lab (done).\n"), "a small model copies a checkbox into its answer")
        XCTAssertTrue(input.contains("[3 00:15] Others: We ship the Android release on Thursday."))

        coordinator.openSummary(of: try XCTUnwrap(text.sentences.first?.summaryOf))
        XCTAssertEqual(coordinator.openMeetingID, release.id)
        XCTAssertEqual(coordinator.openMeetingTab, .summary, "a summary link opens the summary")
    }

    func testAskYourMeetingsSaysWhenNoMeetingIsFromTheTimeOfTheQuestion() async throws {
        // Yesterday is in this week, whatever day the week starts on.
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        _ = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 1)
        summaryAvailability = .unavailable
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What did we decide last week?"), in: .all), "no model is ready, and none is needed")

        guard case let .noMeetingsFrom(week) = coordinator.asks.libraryAnswer?.content else { return XCTFail("\"You have no meetings from last week.\"") }
        XCTAssertEqual(MeetingLibraryPrompt.noMeetings(from: week), "You have no meetings from last week.")

        summaryAvailability = .ready(.localModel)
        XCTAssertTrue(coordinator.askLibrary(.question("What did we decide last month?"), in: .all))

        guard case let .noMeetingsFrom(time) = coordinator.asks.libraryAnswer?.content else { return XCTFail("\"You have no meetings from last month.\"") }
        XCTAssertEqual(MeetingLibraryPrompt.noMeetings(from: time), "You have no meetings from last month.")

        XCTAssertTrue(coordinator.askLibrary(.question("Notes from 3 March 2020?"), in: .all))

        guard case let .noMeetingsFrom(day) = coordinator.asks.libraryAnswer?.content else { return XCTFail("\"You have no meetings from 3 March 2020.\"") }
        let march = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2020, month: 3, day: 3)))
        XCTAssertEqual(day, march.formatted(date: .long, time: .omitted))
        XCTAssertNil(coordinator.asks.libraryWorking)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [], "no model runs")

        await summaryModel.nameTopic("none")
        XCTAssertTrue(coordinator.askLibrary(.question("Any feedback for me last month?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("Any feedback for me last month?") }
        XCTAssertTrue(answered)
        guard case .noMeetingsFrom("last month") = coordinator.asks.libraryAnswer?.content else { return XCTFail("the model finds no subject in the question") }

        let yesterday = "What did we decide yesterday?"
        await summaryModel.answerQuestions(with: ["You ship the Android release on Thursday [00:45]."])
        let requests = await summaryModel.kinds.count
        XCTAssertTrue(coordinator.askLibrary(.question(yesterday), in: .all))
        let decided = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(yesterday) }
        XCTAssertTrue(decided)
        let asked = await summaryModel.kinds.dropFirst(requests)
        XCTAssertTrue(asked.contains(.answer), "with no saved summary, the model reads the transcripts")
    }

    func testAskYourMeetingsKeepsNoFactAfterALeadingNotSaid() async throws {
        let release = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        try await store.saveSummary("## Overview\nThe team agreed to ship the Android release on Thursday.", for: release.id)
        await summaryModel.answerQuestions(with: [
            "Your meetings do not say. Priya owns the pricing page copy for the launch [1 01:00]. You agreed to ship the Android release on Thursday [1].",
            "Your meetings do not say.",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who owns the hiring plan?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [], "linked facts that share no word with the question do not answer it")
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        let answerInputs = zip(kinds, inputs).filter { $0.0 == .answer }.map(\.1)
        XCTAssertEqual(answerInputs.count, 2, "an empty answer from a summary and found lines asks again with the lines alone")
        XCTAssertFalse(answerInputs.last?.contains("The team agreed to ship the Android release on Thursday.") ?? true, "the second request holds no summary")
    }

    func testAskYourMeetingsAsksTheLinesAloneAfterARefusalInOtherWords() async throws {
        let outage = try await transcribedMeeting([(.them, "Femi noticed the outage before support did.")])
        try await store.saveSummary("## Overview\nThe outage took 40 minutes.", for: outage.id)
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The office move is in March.")])
        await summaryModel.answerQuestions(with: [
            .success("The meeting minutes do not state who noticed the outage first [1]."),
            .success("Femi noticed the outage first [1 00:15]."),
            .success("The meeting minutes do not state who ended the outage [1]."),
            .success("The transcript lines do not say who ended the outage before support did [1 00:15]."),
            .success("The meeting minutes do not state who fixed the outage [1]."),
            .failure(.failed(.truncated)),
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who noticed the outage first?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["Femi noticed the outage first."])
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [outage.id])

        for verb in ["ended", "fixed"] {
            XCTAssertTrue(coordinator.askLibrary(.question("Who \(verb) the outage?"), in: .all))
            let refused = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("Who \(verb) the outage?") }

            XCTAssertTrue(refused)
            guard case let .answer(refusal) = coordinator.asks.libraryAnswer?.content else { return XCTFail("a refusal") }
            XCTAssertEqual(refusal.sentences.map(\.text), ["The meeting minutes do not state who \(verb) the outage."], "the second reply is a refusal or not complete")
        }
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, Array(repeating: [.topic, .searchWords, .answer, .answer], count: 3).flatMap { $0 })
    }

    func testAskYourMeetingsAboutASubjectOfLastMonthReadsAMeetingOfThisMonth() async throws {
        let churn = try await transcribedMeeting([(.them, "The churn last month was 3.7 percent.")])
        await summaryModel.answerQuestions(with: ["The churn last month was 3.7 percent [1 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What was the churn last month?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        XCTAssertEqual(answer.read, [churn.id], "a question with a subject reads meetings outside its time")
        guard case let .answer(text) = answer.content else { return XCTFail("an answer, not \"You have no meetings from last month.\"") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [churn.id])
    }

    func testAskYourMeetingsKeepsAYesOrNoAnswerThatAddsNoWordToTheQuestion() async throws {
        let roadmap = try await transcribedMeeting([(.you, "We are not shipping dark mode this quarter.")])
        await summaryModel.answerQuestions(with: ["You are not shipping dark mode this quarter [1 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Do we ship dark mode this quarter?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["You are not shipping dark mode this quarter."])
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [roadmap.id])
    }

    func testAskYourMeetingsLinksAMarkWithAWrongMeetingNumberByTheTimeOfTheLine() async throws {
        let roadmap = try await transcribedMeeting([(.you, "Dark mode moves to the spring release.")])
        await summaryModel.answerQuestions(with: ["Dark mode moves to the spring release [2 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When does dark mode ship?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [roadmap.id], "the prompt has no meeting 2, so the time of meeting 1's line tells the meeting")
    }

    func testAskYourMeetingsWithOneMeetingAsksAsItsPageDoes() async throws {
        let release = try await transcribedMeeting()
        try await store.saveNotes("Launch budget: 4,000 euros.", for: release.id)
        await summaryModel.answerQuestions(with: ["The launch budget is 4,000 euros. Priya owns the pricing page copy for the launch [01:00]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What do we know about the launch?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let inputs = await summaryModel.inputs
        let input = try XCTUnwrap(inputs.last)
        XCTAssertTrue(input.contains("<notes>\nLaunch budget: 4,000 euros.\n</notes>"), "the Ask reads the notes, as the meeting's page does")
        XCTAssertTrue(input.contains("[00:15] User: Morning everyone, thanks for joining the call today."), "and the whole transcript")
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["The launch budget is 4,000 euros.", "Priya owns the pricing page copy for the launch."])
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [nil, release.id])
    }

    func testAskYourMeetingsAboutTheLastMeetingAsksAsItsPageDoes() async throws {
        let me = MeetingAttendee(name: "Sam Rivera", email: "sam@example.com", isMe: true)
        let standup = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        _ = try await store.update(standup.id) { $0.title = "Standup" }
        let withDana = try await linkedMeeting(daysAgo: 2, [(.them, "The badge on the job card is blue.")], attendees: [
            me, MeetingAttendee(name: "Dana Kowalski", email: "dana@northwind.dev", isMe: false),
        ])
        let newest = try await linkedMeeting(daysAgo: 0, [(.them, "We ship the Android release on Thursday.")], attendees: [
            me, MeetingAttendee(name: "Tom Becker", email: "tom@harbor.dev", isMe: false),
        ])
        await summaryModel.answerQuestions(with: [
            "The Android release ships on Thursday [00:15].",
            "The badge on the job card is blue [00:15].",
            "The office move is in March [00:15].",
            "The Android release ships on Thursday [00:15].",
            "The badge on the job card is blue [2 00:15].",
            "The Android release ships on Thursday [1 00:15].",
            "The badge on the job card is blue [2 00:15].",
            "The Android release ships on Thursday [1 00:15].",
            "The Android release ships on Thursday [1 00:15].",
            "This meeting does not say.",
            "This meeting does not say.",
        ])
        await summaryModel.nameTopic("none")
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, read, asked) in [
            ("What did we decide in the last meeting?", [newest.id], "What did we decide in this meeting?"),
            ("Recap my last call with Dana", [withDana.id], "Recap this meeting with Dana"),
            ("open points from the last standup", [standup.id], "open points from this meeting"),
            ("What were the last meeting's open points?", [newest.id], "What were this meeting's open points?"),
            ("What did Tom and Dana say about the badge in the last meeting?", [newest.id, withDana.id], "What did Tom and Dana say about the badge in the last meeting?"),
            ("What changed since the last meeting?", [newest.id], "What changed since the last meeting?"),
            ("Recap the last meeting for the badge", [newest.id, withDana.id], "Recap the last meeting for the badge"),
            ("What did we decide in the last meeting this week?", [newest.id], "What did we decide in the last meeting this week?"),
            ("Summarize the last meeting and the standup", [newest.id], "Summarize the last meeting and the standup"),
            ("What did Tom say about the badge in the last meeting?", [newest.id], "What did Tom say about the badge in this meeting?"),
        ] as [(String, Set<UUID>, String)] {
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.read, read, question)
            let input = await summaryModel.inputs.last ?? ""
            XCTAssertTrue(input.contains("Question: \(asked)\n"), input)
        }
    }

    func testAskYourMeetingsAboutTheTasksOfADayReadsTheMeetingsOfThatDay() async throws {
        clock = Calendar.current.startOfDay(for: clock).addingTimeInterval(12 * 3_600)
        var meetings: [MeetingRecord] = []
        for (daysAgo, fact) in [(8, "The office moves in March."), (1, "Tom tests the phones on Tuesday."), (1, "Dana orders the badges on Monday."), (0, "The lift is out of order.")] {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo, [(.them, fact)])
            try await store.saveSummary("## Overview\n\(fact)", for: meeting.id)
            meetings.append(meeting)
        }
        let all = Set(meetings.map(\.id)), yesterday = Set(meetings[1 ... 2].map(\.id))
        let day = { MeetingLibraryPrompt.day(meetings[$0].startedAt, calendar: .current) }
        await summaryModel.answerQuestions(with: Array(repeating: "Dana orders the badges on Monday [1]. Dana orders the badges on Monday [2].", count: 10))
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, read, mark, marks, hasRule) in [
            ("Who orders the badges, as we said yesterday?", all, "\(day(1)) (yesterday).", 2, true),
            ("Who was on leave yesterday?", all, "\(day(1)) (yesterday).", 2, true),
            ("Are yesterday's tasks done?", all, "\(day(1)) (yesterday).", 2, true),
            ("Did we do yesterdays tasks?", all, "\(day(1)) (yesterday).", 2, true),
            ("What is still open as of today?", all, "(today)", 0, false),
            ("Anything new since yesterday?", all, "(yesterday)", 0, false),
            ("Who orders the badges, as we said yesterday or today?", all, "(yesterday or today).", 3, true),
            ("What did we discuss today and yesterday?", all.subtracting([meetings[0].id]), "(yesterday or today).", 3, false),
            ("What changed from yesterday to today?", all, "day)", 0, false),
        ] {
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.read, read, question)
            let input = await summaryModel.inputs.last ?? ""
            XCTAssertEqual(input.components(separatedBy: mark).count - 1, marks, question)
            XCTAssertEqual(input.contains(" marks the meetings of "), hasRule, question)
        }
        for (question, picked, heading) in [
            ("What are the action items from yesterday?", yesterday, "Open action items from yesterday’s meetings"),
            ("Which tasks from yesterday are open?", yesterday, "Open action items from yesterday’s meetings"),
            ("What did I commit to for today?", all, "Your open action items due today"),
            ("Summarize my tasks for today.", all, "Your open action items due today"),
        ] {
            let (ask, list) = try await openWork(question, in: coordinator)
            XCTAssertEqual(list.meetingCount, picked.count, question)
            XCTAssertEqual(MeetingOpenWorkText.heading(ask.work), heading, question)
        }
    }

    func testAskYourMeetingsListsTheOpenActionItemsOfAPersonFromTheSummariesWithNoModel() async throws {
        let me = MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true)
        let standup = try await summarizedMeeting("""
        ## Action items
        - [ ] Tom will send the phone models.
        - [x] Tom will book the test lab.
        - [ ] Priya will order the two Samsung phones.
        - [ ] Kishan will ask Meera for the models.
        - [ ] Need to check the SIM cards.
        - [ ] Send the minutes to Meera, Tom and Priya.
        - [ ] Send the deck to Meera, Tom.
        - [ ] Will: Send the release notes.
        - [ ] Will will check the crash reports.
        """, attendees: [me, MeetingAttendee(name: "Tom Lee", email: "tom@acme.co.uk", isMe: false), MeetingAttendee(name: "May Chen", email: "may@acme.co.uk", isMe: false)])
        _ = try await transcribedMeeting(daysAgo: 1)
        // Keep transcripts deleted the transcript and a new summary failed:
        // the saved summary stays.
        let review = try await transcribedMeeting(daysAgo: 2)
        try await store.saveSummary("## Action items\n- [ ] Tom will renew the certificate.\n- [ ] Lena will book the audit.", for: review.id)
        let deleted = clock
        _ = try await store.update(review.id) {
            $0.title = "Certificate review"
            $0.transcriptDeletedAt = deleted
            $0.status = .summaryFailed
        }
        let coordinator = makeCoordinator()
        await coordinator.start()

        let toms = try await openWork("What does Tom have to do?", in: coordinator)
        let listed = await coordinator.actionItemGroups(of: coordinator.recordedMeetings)

        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [], "the list needs no model")
        XCTAssertEqual(listed.first { $0.meetingID == review.id }?.items.map(\.text), ["Tom will renew the certificate.", "Lena will book the audit."], "Open action items lists what the answer counts")
        XCTAssertFalse(coordinator.canCheckActionItems(of: review.id))
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("open_items"))
        XCTAssertNil(event("meeting_asked")?["provider"])
        XCTAssertEqual(MeetingOpenWorkText.heading(toms.ask.work), "Tom’s open action items")
        XCTAssertEqual(toms.list.rows.map(\.row.item.text), ["Tom will send the phone models.", "Send the deck to Meera, Tom.", "Tom will renew the certificate."], "no done item, and no item of another person")
        XCTAssertEqual(MeetingOpenWorkText.lines(toms.ask.work, list: toms.list, shownRows: 20), [
            "From the summaries of 2 meetings.",
            "No summary was read for 1 meeting.",
            "2 open items do not say who does them. They can be Tom’s.",
        ], "the people that get the minutes do not send them")

        let mine = try await openWork("What do I have to do?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.heading(mine.ask.work), "Your open action items")
        let ask = try XCTUnwrap(mine.list.rows.first)
        XCTAssertEqual(mine.list.rows.map(\.row.item.text), ["Kishan will ask Meera for the models."], "the user's first name is the user")
        let byName = try await openWork("What does Kishan have to do?", in: coordinator)
        XCTAssertEqual(byName.list.rows.map(\.row.item.text), ["Kishan will ask Meera for the models."])
        let will = try await openWork("What does Will have to do?", in: coordinator)
        XCTAssertEqual(will.list.rows.map(\.row.item.text), ["Will: Send the release notes.", "Will will check the crash reports."], "a name that is also a word")
        let lena = try await openWork("What does Lena have to do?", in: coordinator)
        XCTAssertEqual(lena.list.rows.map(\.row.item.text), ["Lena will book the audit."], "a name only in a summary that stayed after a failed one")
        let saturday = try await openWork("What are my action items from Saturday's release sync?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.noMeetings(saturday.ask.work, list: saturday.list), "You have no meetings named Release sync from Saturday.")
        let titled = "What does Tom have to do from the release sync?"
        let titledToms = try await openWork(titled, in: coordinator)
        XCTAssertEqual(titledToms.list.rows.map(\.row.item.text), ["Tom will send the phone models.", "Send the deck to Meera, Tom."], "not the item of the certificate review")
        let revision = coordinator.listTextRevision
        try await coordinator.rename(standup.id, to: "Phone order")
        XCTAssertGreaterThan(coordinator.listTextRevision, revision, "the open answer reads its meetings again after a rename")
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        guard answer.request == .question(titled), case let .openWork(titledAsk) = answer.content else { return XCTFail("the answer stays after a rename") }
        let renamed = await coordinator.openWorkSource(of: answer.meetings)
        let again = MeetingOpenWorkList(titledAsk, groups: renamed.groups, meetings: renamed.meetings, checkedHere: [], calendar: .current)
        XCTAssertEqual(again.rows.map(\.row.item.text), ["Tom will send the phone models.", "Send the deck to Meera, Tom."], "a rename after the question keeps its meetings")

        let checked = await coordinator.setActionItem(standup.id, key: ask.row.item.key, done: true, from: .ask)
        XCTAssertTrue(checked)
        XCTAssertEqual(event("meeting_action_item_checked")?["kind"], .label("ask"))
        let done = try await openWork("What do I have to do?", in: coordinator)
        XCTAssertEqual(done.list.rows, [])
        XCTAssertEqual(MeetingOpenWorkText.lines(done.ask.work, list: done.list, shownRows: 20), [
            "No open action item in the summaries of 2 meetings names you.",
            "No summary was read for 1 meeting.",
            "2 open items do not say who does them. They can be yours.",
        ], "the list tells what the summaries do not hold, not that the user has nothing to do")

        let may = "What does May have to do?"
        await summaryModel.answerQuestions(with: ["May books the room."])
        XCTAssertTrue(coordinator.askLibrary(.question(may), in: .all))
        let mayAnswered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(may) }
        XCTAssertTrue(mayAnswered)
        guard case .answer = coordinator.asks.libraryAnswer?.content else { return XCTFail("no item can name a person called May, so the model answers") }
    }

    func testAskYourMeetingsGivesAColleagueWithTheUsersFirstNameTheirOwnItems() async throws {
        let me = MeetingAttendee(name: "Alex Smith", email: "alex@example.com", isMe: true)
        _ = try await summarizedMeeting("""
        ## Action items
        - [ ] Alex Chen will submit the budget.
        - [ ] You will book the room.
        """, attendees: [me, MeetingAttendee(name: "Alex Chen", email: "alex@acme.co.uk", isMe: false)])
        let coordinator = makeCoordinator()
        await coordinator.start()

        let mine = try await openWork("What do I have to do?", in: coordinator)
        let alex = try await openWork("What does Alex have to do?", in: coordinator)

        XCTAssertEqual(mine.list.rows.map(\.row.item.text), ["You will book the room."], "the budget is the colleague's")
        XCTAssertEqual(alex.list.rows.map(\.row.item.text), ["Alex Chen will submit the budget."])
    }

    func testAskYourMeetingsListsTheDecisionsOfATimeFromTheSummariesWithNoModel() async throws {
        // Last week is 7 and 8 days ago, whatever day the week starts on.
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        let launch = try await transcribedMeeting(daysAgo: 7)
        try await store.saveSummary("""
        ## Overview
        The team planned the launch.

        ## Decisions
        - Ship the Android release on Thursday.
        - Keep the old pricing.

        ## Action items
        - [ ] Tom will send the phone models.
        """, for: launch.id)
        _ = try await store.update(launch.id) { $0.title = "Launch plan" }
        let hiring = try await transcribedMeeting(daysAgo: 8)
        try await store.saveSummary("## Overview\nThe team talked about hiring.\n\n## Action items\n- [ ] Priya will post the job.", for: hiring.id)
        let older = try await transcribedMeeting(daysAgo: 30)
        try await store.saveSummary("## Decisions\n- Move the office in March.", for: older.id)
        let today = try await transcribedMeeting()
        try await store.saveSummary("## Action items\n- [ ] You will book the room.\n- [ ] Tom will send the deck.", for: today.id)
        let coordinator = makeCoordinator()
        await coordinator.start()

        let lastWeek = try await libraryAnswer("What did we decide last week?", in: coordinator)
        XCTAssertEqual(lastWeek.sentences.map(\.text), [
            "Decisions in the summaries of 2 meetings from last week:",
            "Launch plan",
            "Ship the Android release on Thursday.",
            "Keep the old pricing.",
        ], "the meeting of last month is not read")
        XCTAssertEqual(lastWeek.sentences.map(\.start), [.line, .meeting, .item, .item], "a list of one kind has no section rows")
        XCTAssertEqual(lastWeek.sentences.map(\.summaryOf), [nil, launch.id, nil, nil], "the title opens the summary")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.coverage, "Found none listed in 1 other summary.", "the notes go below the list")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.read, [launch.id, hiring.id])
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("summary_items"))
        XCTAssertNil(event("meeting_asked")?["provider"], "no model ran")

        let none = try await libraryAnswer("Any open questions from last week?", in: coordinator)
        XCTAssertEqual(none.sentences.map(\.text), ["Found no listed open questions in the summaries of 2 meetings from last week."])

        let newest = try await libraryAnswer("What did we decide?", in: coordinator)
        XCTAssertEqual(newest.sentences.map(\.text), [
            "Decisions in the summaries of your 4 newest meetings:",
            "Launch plan",
            "Ship the Android release on Thursday.",
            "Keep the old pricing.",
            "Release sync",
            "Move the office in March.",
        ], "a question with no time reads the newest meetings")
        XCTAssertEqual(newest.sentences.compactMap(\.summaryOf), [launch.id, older.id], "each title links the summary of its own meeting")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.coverage, "Found none listed in 2 other summaries.")

        let joined = try await libraryAnswer("What did we decide yesterday and today?", in: coordinator)
        XCTAssertEqual(joined.sentences.map(\.text), ["Found no listed decisions in the summary of 1 meeting from yesterday or today."], "two joined days are one time")

        let mine = try await libraryAnswer("What are my action items from today's calls?", in: coordinator)
        XCTAssertEqual(mine.sentences.map(\.text), [
            "Your action items in the summary of 1 meeting from today:",
            "Release sync",
            "You will book the room.",
        ], "Open action items does not take a question about today's calls, and the list keeps only the user's items")

        let recent = try await libraryAnswer("What did I say I would do in the last 10 days?", in: coordinator)
        XCTAssertTrue(recent.sentences.first?.text.hasPrefix("Your action items in the summaries of 3 meetings from ") == true, recent.sentences.first?.text ?? "")
        XCTAssertEqual(recent.sentences.dropFirst().map(\.text), [
            "Release sync",
            "You will book the room.",
        ], "a summary with only the items of other people is counted")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.coverage, "Found none listed in 2 other summaries.")
        func shown(_ question: String) async -> String {
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) && coordinator.asks.libraryWorking == nil }
            XCTAssertTrue(answered, question)
            return String(describing: coordinator.asks.libraryAnswer?.content)
        }
        let december = await shown("What did we decide in December?")
        let typed = await shown("What did we decide in Decemeber?")
        XCTAssertEqual(typed, december, "a typing error in a month name")
        XCTAssertTrue(december.contains("Move the office in March."), december)
        var kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [], "the lists need no model")

        for question in ["What was our biggest decision?", "What was the decision?", "What did we decide in the Monday meetings?", "What did we decide in the Monday Meetings?", "What did I say I'd do today?", "What were the December numbers?", "What numbers came up last week?"] {
            await summaryModel.answerQuestions(with: ["Keep the old pricing [1]."])
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) && coordinator.asks.libraryWorking == nil }
            XCTAssertTrue(answered, question)
            XCTAssertNotEqual(event("meeting_asked")?["outcome"], .label("summary_items"), "a question for one item, a weekly meeting, work that is due or the numbers of a time gets no list: \(question)")
            if case .noMeetingsFrom = coordinator.asks.libraryAnswer?.content {
                XCTFail("the model reads it, not one day with no meetings: \(question)")
            }
        }

        await summaryModel.answerQuestions(with: ["You agreed to ship the Android release on Thursday [1]."])
        let short = try await libraryAnswer("What did we decide last week, in one sentence?", in: coordinator)
        kinds = await summaryModel.kinds
        XCTAssertTrue(kinds.contains(.answer), "a question that names its length goes to the model")
        XCTAssertNotEqual(short.sentences.first?.text, "Decisions in the summaries of 2 meetings from last week:")

        try await store.saveSummary("\n", for: today.id)
        await summaryModel.answerQuestions(with: ["You will book the room [1]."])
        let cleared = try await libraryAnswer("What did we decide today?", in: coordinator)
        XCTAssertNotEqual(cleared.sentences.first?.text, "Found no listed decisions in the summary of 1 meeting from today.", "a blank summary is no summary, so the model reads the transcript")
        XCTAssertNotEqual(event("meeting_asked")?["outcome"], .label("summary_items"))

        try await store.saveSummary("## Action items\n- [ ] Tom will send the deck.\n\n## Open questions\n- [ ] Tom will send the deck", for: today.id)
        let open = try await libraryAnswer("What is still open from today?", in: coordinator)
        XCTAssertEqual(open.sentences.map(\.text).filter { $0.hasPrefix("Tom will send the deck") }, ["Tom will send the deck"], "a line under two sections shows once, in its first wording")
    }

    func testALongListShowsTheNewestMeetingsUpToItsRowLimit() async throws {
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        let perMeeting = MeetingReportKind.shownRows / 4 - 1
        let decisions = { (week: Int, count: Int) in "## Decisions\n" + (1 ... count).map { "- Decision \(week).\($0) keeps the plan." }.joined(separator: "\n") }
        var meetings: [MeetingRecord] = []
        for week in 1 ... 6 {
            let meeting = try await transcribedMeeting(daysAgo: 4 + week)
            try await store.saveSummary(decisions(week, perMeeting), for: meeting.id)
            _ = try await store.update(meeting.id) { $0.title = "Week \(week)" }
            meetings.append(meeting)
        }
        let coordinator = makeCoordinator()
        await coordinator.start()

        let list = try await libraryAnswer("What did we decide last week?", in: coordinator)

        XCTAssertEqual(Array(list.sentences.prefix(2).map(\.text)), ["Decisions in the summaries of 6 meetings from last week:", "Shows the newest 4 of 6 meetings."])
        XCTAssertEqual(list.sentences.filter { $0.start == .meeting }.map(\.text), ["Week 1", "Week 2", "Week 3", "Week 4"], "the next meeting takes the list past its limit")
        XCTAssertEqual(list.sentences.filter { $0.start == .item }.count, 4 * perMeeting, "each meeting takes its title row and its items")
        XCTAssertTrue(list.text { _ in "" }.hasPrefix("Decisions in the summaries of 6 meetings from last week:\nShows the newest 4 of 6 meetings.\n"), "Copy has the line of the page")

        try await store.saveSummary(decisions(1, MeetingReportKind.shownRows), for: meetings[0].id)
        let long = try await libraryAnswer("What was decided last week?", in: coordinator)

        XCTAssertEqual(long.sentences.filter { $0.start == .meeting }.map(\.text), ["Week 1"], "the newest meeting shows all its items, also past the limit")
        XCTAssertEqual(long.sentences.filter { $0.start == .item }.count, MeetingReportKind.shownRows)
        XCTAssertEqual(long.sentences[1].text, "Shows the newest 1 of 6 meetings.")
    }

    func testAListOfTwoKindsShowsEachMeetingAsATitleWithItsKindsAndItsLink() async throws {
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        let launch = try await transcribedMeeting(daysAgo: 7)
        try await store.saveSummary("## Action items\n- [ ] Tom will send the phone models.\n- [x] Priya booked the room.\n\n## Open questions\n- Who signs the contract?", for: launch.id)
        _ = try await store.update(launch.id) { $0.title = "Launch plan" }
        let hiring = try await transcribedMeeting(daysAgo: 8)
        try await store.saveSummary("## Action items\n- [ ] Priya will post the job.", for: hiring.id)
        _ = try await store.update(hiring.id) { $0.title = "Ready to hire?" }
        let app = try FlowApp(self)
        await app.launch()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 571, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: MeetingLibraryAsk(meetings: coordinator, appState: app.appState, scope: .all, placeholder: "Ask").frame(width: 571, height: 680))
        window.contentView?.layoutSubtreeIfNeeded()

        let open = try await libraryAnswer("What is still open from last week?", in: coordinator)
        try await Task.sleep(for: .milliseconds(100))
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(open.sentences.map(\.text), [
            "Open questions and open action items in the summaries of 2 meetings from last week:",
            "Launch plan", "Open questions", "Who signs the contract?", "Open action items", "Tom will send the phone models.",
            "Ready to hire?", "Open action items", "Priya will post the job.",
        ])
        XCTAssertEqual(open.sentences.map(\.start), [.line, .meeting, .section, .item, .section, .item, .meeting, .section, .item], "each meeting shows the kinds of the question, also with items of one kind")
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        let linkText = coordinator.linkText(in: answer)
        let launchDay = MeetingDayText.text(launch.startedAt, now: clock)
        let hiringDay = MeetingDayText.text(hiring.startedAt, now: clock)
        XCTAssertEqual(open.text { "(\(linkText($0)))" }, """
        Open questions and open action items in the summaries of 2 meetings from last week:

        Launch plan (\(launchDay) · Summary)
        Open questions
        - Who signs the contract?
        Open action items
        - Tom will send the phone models.

        Ready to hire? (\(hiringDay) · Summary)
        Open action items
        - Priya will post the job.
        """, "Copy puts a blank line before each title, and a title's link does not repeat it or take its end mark")

        let text = try XCTUnwrap(Self.textViews(in: window.contentView).first { $0.string.contains("Launch plan") })
        let storage = try XCTUnwrap(text.textStorage)
        let string = storage.string as NSString
        let links = (text.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        let spoken = links.map { $0.replacing("\u{00A0}", with: " ").replacing("\u{202F}", with: " ").split(separator: " ").joined(separator: " ") }
        XCTAssertEqual(spoken, ["Launch plan \(launchDay) · Summary", "Ready to hire? \(hiringDay) · Summary"], "VoiceOver reads each title with its day")

        let hiringTitle = string.range(of: "Ready to hire?")
        guard hiringTitle.location != NSNotFound else { return XCTFail("the page shows the title with its question mark") }
        let url = try XCTUnwrap(storage.attribute(.link, at: hiringTitle.location, effectiveRange: nil))
        XCTAssertEqual(storage.attribute(.link, at: hiringTitle.location + hiringTitle.length - 1, effectiveRange: nil) as? URL, url as? URL, "a title keeps its question mark inside its link")
        XCTAssertEqual(text.delegate?.textView?(text, clickedOnLink: url, at: hiringTitle.location), true)
        XCTAssertEqual(coordinator.openMeetingID, hiring.id, "a click on a title opens its meeting")
        XCTAssertEqual(coordinator.openMeetingTab, .summary)
    }

    func testAskYourMeetingsListsTheItemsOfOneKindWhileASummaryRunsAndWithNoModel() async throws {
        clock = Calendar.current.startOfDay(for: clock).addingTimeInterval(12 * 3_600)
        let yesterday = try await transcribedMeeting(daysAgo: 1)
        _ = try await store.update(yesterday.id) { $0.endedAt = $0.startedAt.addingTimeInterval(1_800) }
        try await store.saveSummary("## Decisions\n- Keep the old pricing.\n\n## Action items\n- [ ] Them will send the contract tomorrow.\n- [ ] You will book the room.\n- [x] Tom will send You the invoice.", for: yesterday.id)
        let running = try await transcribedMeeting(daysAgo: 2)
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let today = clock.formatted(Date.VerbatimFormatStyle(format: "\(weekday: .abbreviated) \(day: .defaultDigits) \(month: .abbreviated)", locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: .current))
        let summary = Task { await coordinator.regenerate(running.id) }
        let held = await waitUntil { await self.summaryModel.waiting }
        XCTAssertTrue(held)

        let decided = try await libraryAnswer("What did we decide yesterday?", in: coordinator)
        XCTAssertEqual(decided.sentences.map(\.text), ["Decisions in the summary of 1 meeting from yesterday:", "Release sync", "Keep the old pricing."])
        let waiting = await summaryModel.waiting
        XCTAssertTrue(waiting, "the list does not wait for the summary of another meeting, and the summary goes on")

        summaryAvailability = .unavailable
        let others = try await libraryAnswer("What did others promise yesterday?", in: coordinator)
        XCTAssertEqual(others.sentences.map(\.text), ["Action items of other people in the summary of 1 meeting from yesterday:", "Release sync", "They will send the contract \(today).", "Tom will send you the invoice (done)."], "no model is ready, and none is needed; an item that starts with \"Them will\" is not the user's; a checked task says that it is done; \"tomorrow\" of yesterday's meeting is today's date")
        let due = try await openWork("What is due today?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.copy(due.list.rows, done: { _ in false }, label: { _ in "Release sync" }), "- [ ] They will send the contract \(today). (Release sync)", "\"tomorrow\" of yesterday's meeting is today's date next to \"due today\", and an old label is a pronoun")
        XCTAssertEqual(due.list.rows.map(\.row.item.text), ["Them will send the contract tomorrow."], "a check and the reminders keep the item's own words")
        let all = try await libraryAnswer("Show me all tasks from yesterday", in: coordinator)
        XCTAssertEqual(all.sentences.map(\.text), ["Action items in the summary of 1 meeting from yesterday:", "Release sync", "They will send the contract \(today).", "You will book the room.", "Tom will send you the invoice (done)."], "\"all\" with a time of meetings asks for the done items too, not for the open work")
        await summaryModel.open()
        await summary.value
    }

    func testAskYourMeetingsListsTheOpenActionItemsWhenTheLocalModelAsksForTasks() async throws {
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        let planning = try await transcribedMeeting(daysAgo: 7)
        try await store.saveSummary("## Action items\n- [ ] Tom will send the deck.\n- [x] You booked the room.", for: planning.id)
        let pricing = try await transcribedMeeting(daysAgo: 8)
        try await store.saveSummary("## Decisions\n- Keep the old pricing.", for: pricing.id)
        let older = try await transcribedMeeting(daysAgo: 30)
        try await store.saveSummary("## Action items\n- [ ] Dana will paint the office.", for: older.id)
        // "work" can be the topic.
        await summaryModel.nameTopic("none")
        await summaryModel.nameWanted("tasks")
        let coordinator = makeCoordinator()
        await coordinator.start()

        let answer = try await libraryAnswer("What unfinished work came out of last week?", in: coordinator)

        XCTAssertEqual(answer.sentences.map(\.text), [
            "Open action items in the summaries of 2 meetings from last week:",
            "Release sync",
            "Tom will send the deck.",
        ], "the reply \"tasks\" lists the open action items of the time, and no model writes the answer")
        XCTAssertEqual(answer.sentences.compactMap(\.summaryOf), [planning.id])
        XCTAssertEqual(coordinator.asks.libraryAnswer?.coverage, "Found none listed in 1 other summary.")
        let kinds = await summaryModel.kinds
        XCTAssertTrue(kinds.contains(.wanted))
        XCTAssertFalse(kinds.contains(.answer))
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("summary_items"))
        XCTAssertNil(event("meeting_asked")?["provider"])

        for question in ["What unfinished work and open questions came out of last week?", "What unfinished work and key takeaways came out of last week?"] {
            await summaryModel.answerQuestions(with: ["Tom will send the deck [1]."])
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) && coordinator.asks.libraryWorking == nil }
            XCTAssertTrue(answered, question)
            XCTAssertNotEqual(event("meeting_asked")?["outcome"], .label("summary_items"), "a question for two kinds gets no list of action items: \(question)")
        }
    }

    func testTheFieldOfAskYourMeetingsAnswersFromTheSummariesWithNoModel() async throws {
        summaryAvailability = .unavailable
        let launch = try await transcribedMeeting(daysAgo: 1)
        try await store.saveSummary("## Decisions\n- Keep the old pricing.\n\n## Action items\n- [ ] You will book the room.", for: launch.id)
        _ = try await store.update(launch.id) { $0.summaryEngine = .localModel }
        let unsummarized = try await transcribedMeeting(daysAgo: 2)
        let app = try FlowApp(self)
        await app.launch()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let folder = try await coordinator.createFolder(named: "Hiring", adding: unsummarized.id)
        let policy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(policy) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let placeholder = "Ask your meetings"

        for scope in [MeetingLibraryScope.folder(folder), .all] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: MeetingLibraryAsk(meetings: coordinator, appState: app.appState, scope: scope, placeholder: placeholder).frame(width: 640, height: 480))
            window.makeKeyAndOrderFront(nil)
            var found: NSTextField?
            let shown = await waitUntil {
                window.contentView?.layoutSubtreeIfNeeded()
                found = Self.textField(in: window.contentView, placeholder: placeholder)
                return window.isKeyWindow && found != nil
            }
            XCTAssertTrue(shown)
            let field = try XCTUnwrap(found)
            XCTAssertTrue(field.isEnabled, "the field works with no model")

            func ask(_ question: String) async throws {
                XCTAssertTrue(window.makeFirstResponder(field))
                let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
                editor.insertText(question, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                _ = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) || coordinator.asks.needsModel.contains(scope) }
            }

            try await ask("How many meetings did I have?")
            guard case let .meetingFacts(facts) = coordinator.asks.libraryAnswer?.content, let answer = coordinator.asks.libraryAnswer else { return XCTFail("the facts of the meetings answer") }
            XCTAssertEqual(coordinator.factsAnswer(facts, of: answer).heading.components(separatedBy: ",").first, scope == .all ? "2 meetings" : "1 meeting in this folder")
            guard scope == .all else {
                try await ask("Who owns the budget?")
                XCTAssertTrue(coordinator.asks.needsModel.contains(scope), "the page shows that the answer needs a model")
                XCTAssertEqual(coordinator.asks.libraryDraft(in: scope), "Who owns the budget?", "the question stays in the field")
                window.makeFirstResponder(nil)
                window.contentView = nil
                continue
            }

            try await ask("What did we decide yesterday?")
            guard case let .answer(decided) = coordinator.asks.libraryAnswer?.content else { return XCTFail("a list of one kind answers") }
            XCTAssertEqual(decided.sentences.map(\.text).last, "Keep the old pricing.")

            try await ask("What are my open action items?")
            guard case .openWork = coordinator.asks.libraryAnswer?.content else { return XCTFail("the list of open work answers") }

            try await ask("Who owns the budget?")
            XCTAssertTrue(coordinator.asks.needsModel.contains(scope), "the page shows that the answer needs a model")
            XCTAssertEqual(coordinator.asks.libraryDraft(in: scope), "Who owns the budget?", "the question stays in the field")

            window.makeFirstResponder(nil)
            window.contentView = nil
        }
        await coordinator.indexWrites?.value
    }

    func testAskYourMeetingsAnswersQuestionsAboutTheMeetingsThemselvesWithNoModel() async throws {
        summaryAvailability = .unavailable
        let week = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock))
        clock = try XCTUnwrap(Calendar.current.nextDate(after: week.start, matching: DateComponents(hour: 12, weekday: 4), matchingPolicy: .nextTime))
        let me = MeetingAttendee(name: "Sam Rivera", email: "sam@example.com", isMe: true)
        let design = try await linkedMeeting(daysAgo: 2, attendees: [me, MeetingAttendee(name: "priya shah", email: "priya@acme.co.uk", isMe: false), MeetingAttendee(name: "tom@acme.co.uk", email: "tom@acme.co.uk", isMe: false)])
        _ = try await store.update(design.id) {
            $0.title = "Design review"
            $0.endedAt = $0.startedAt.addingTimeInterval(45 * 60)
        }
        let sync = try await linkedMeeting(daysAgo: 1, attendees: [me, MeetingAttendee(name: "Priya Shah", email: "priya@acme.co.uk", isMe: false), MeetingAttendee(name: "Dev Patel", email: "dev@acme.co.uk", isMe: false)])
        _ = try await store.update(sync.id) {
            $0.title = "Weekly sync"
            $0.endedAt = $0.startedAt.addingTimeInterval(90 * 60)
            $0.pauses = [MeetingPause(start: 30 * 60, end: 50 * 60, endedMeeting: true)]
        }
        let noEnd = try await transcribedMeeting()
        _ = try await store.update(noEnd.id) {
            $0.title = "Imported call"
            $0.endedAt = nil
        }
        let older = try await transcribedMeeting(daysAgo: 8)
        _ = try await store.update(older.id) {
            $0.title = "Budget call"
            $0.endedAt = $0.startedAt.addingTimeInterval(30 * 60)
        }
        let coordinator = makeCoordinator()
        await coordinator.start()
        func answer(_ question: String) throws -> MeetingFactsAnswer {
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all), question)
            let shown = try XCTUnwrap(coordinator.asks.libraryAnswer, question)
            guard shown.request == .question(question), case let .meetingFacts(facts) = shown.content else { return try XCTUnwrap(nil, "no facts answer for \(question)") }
            return coordinator.factsAnswer(facts, of: shown)
        }

        let count = try answer("How many meetings did I have this week?")
        XCTAssertEqual(count.heading, "3 meetings from this week, 1 h 55 min in the 2 with a length:")
        XCTAssertEqual(count.rows.map(\.meeting), [noEnd.id, sync.id, design.id], "newest first")
        XCTAssertTrue(count.rows[1].text.hasPrefix("Weekly sync, ") && count.rows[1].text.hasSuffix(", 1 h 10 min"), "the time between the end and the continuation is left out")
        XCTAssertEqual(count.notes, ["1 meeting has no length."])
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("meeting_facts"))
        XCTAssertNil(event("meeting_asked")?["provider"], "no model ran")

        XCTAssertEqual(try answer("how much time did i spend in meetings in the last 30 days").heading, "2 h 25 min in 3 of the 4 meetings from the last 30 days:")
        let longest = try answer("What was my longest meeting this week?")
        XCTAssertEqual(longest.heading, "The longest of the 2 meetings from this week with a length:")
        XCTAssertEqual(longest.rows.map(\.meeting), [sync.id, design.id])
        XCTAssertEqual(try answer("shortest call in the last 30 days").rows.map(\.meeting), [older.id, design.id, sync.id])
        XCTAssertEqual(try answer("How many meetings did I have last month?").heading, "No meetings from last month.")
        XCTAssertEqual(try answer("How many meetings did I have from Monday until now?").rows.map(\.meeting), [noEnd.id, sync.id, design.id], "\"until now\" runs the time up to today")
        let dayFormat = DateFormatter()
        dayFormat.locale = Locale(identifier: "en_US_POSIX")
        dayFormat.dateFormat = "d MMMM"
        let span = "since \(dayFormat.string(from: clock.addingTimeInterval(-9 * 86_400))) until \(dayFormat.string(from: clock.addingTimeInterval(-7 * 86_400)))"
        XCTAssertFalse(coordinator.askLibrary(.question("How many meetings did I have \(span)?"), in: .all), "a time with its own last day does not run up to today")
        XCTAssertFalse(coordinator.askLibrary(.question("How long have I been on the call?"), in: .all), "the call can be the one that records")
        XCTAssertFalse(coordinator.askLibrary(.question("Which Monday call was the longest?"), in: .all), "the Monday call can be a weekly call")

        let people = try answer("Who did I meet this week?")
        XCTAssertEqual(people.heading, "The invitations of 2 of the 3 meetings from this week list 2 names:")
        XCTAssertEqual(people.rows.map(\.text), ["Priya Shah, 2 meetings", "Dev Patel, 1 meeting"], "a name counts once for each meeting, in any case, as the newest invitation writes it; an email address is no name")
        XCTAssertEqual(people.notes, ["1 meeting has no invitation.", "Invitations do not show who joined."])
        func shownNow() throws -> MeetingFactsAnswer {
            let shown = try XCTUnwrap(coordinator.asks.libraryAnswer, "the answer stays")
            guard case let .meetingFacts(facts) = shown.content else { return try XCTUnwrap(nil, "the answer stays") }
            return coordinator.factsAnswer(facts, of: shown)
        }
        await coordinator.link(sync.id, to: nil)
        let unlinked = try shownNow()
        XCTAssertEqual(unlinked.heading, "The invitation of 1 of the 3 meetings from this week lists 1 name:", "the answer shows the invitations as they are now")
        XCTAssertEqual(unlinked.rows.map(\.text), ["priya shah, 1 meeting"])

        _ = try answer("Which meetings did I have this week?")
        try await coordinator.rename(design.id, to: "Pricing review")
        XCTAssertTrue(try shownNow().rows[2].text.hasPrefix("Pricing review, "), "a row shows the title as it is now")

        XCTAssertFalse(coordinator.askLibrary(.question("How many calls with Priya this week?"), in: .all), "a question that names a person needs a model")
        XCTAssertTrue(coordinator.asks.needsModel.contains(.all))

        // "late" can ask for open work: when no action item answers, the facts answer.
        try await store.saveSummary("## Action items\n- [ ] Priya will send the deck.", for: older.id)
        XCTAssertTrue(coordinator.askLibrary(.question("List meetings in late December"), in: .all))
        let late = await waitUntil {
            if case .meetingFacts = coordinator.asks.libraryAnswer?.content { return true }
            return false
        }
        XCTAssertTrue(late, "the facts answer after the open work reads no list")
        XCTAssertEqual(try shownNow().heading, "No meetings from late December.")
        await coordinator.indexWrites?.value
    }

    func testAskYourMeetingsEndsYesterdayAtMidnightWhenTheClocksSkipMidnight() async throws {
        summaryAvailability = .unavailable
        let zone = NSTimeZone.default
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        addTeardownBlock { NSTimeZone.default = zone }
        // Sun 6 Sep 2026 starts at 1:00 AM in Santiago: the clocks skip midnight.
        clock = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 12)))
        func meeting(at start: DateComponents, minutes: Double, status: MeetingStatus = .done) async throws -> MeetingRecord {
            var meeting = MeetingRecord(title: "Release sync", startedAt: try XCTUnwrap(Calendar.current.date(from: start)), tracks: [.you, .them], status: status, templateID: "general")
            meeting.endedAt = meeting.startedAt.addingTimeInterval(minutes * 60)
            try await store.create(meeting)
            try await store.appendSegment(MeetingSegment(id: UUID(), track: .them, audioStart: 0, audioEnd: 5 * MeetingAudioFormat.sampleRate, text: "The release is on track."), to: meeting.id)
            return meeting
        }
        let sunday = try await meeting(at: DateComponents(year: 2026, month: 9, day: 6, hour: 15), minutes: 45)
        let fewWords = try await meeting(at: DateComponents(year: 2026, month: 9, day: 6, hour: 18), minutes: 5, status: .noSpeech)
        _ = try await meeting(at: DateComponents(year: 2026, month: 9, day: 7, hour: 0, minute: 30), minutes: 15)
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("How many meetings did I have yesterday?"), in: .all))
        let shown = try XCTUnwrap(coordinator.asks.libraryAnswer)
        guard case let .meetingFacts(facts) = shown.content else { return XCTFail("no facts answer") }
        XCTAssertEqual(coordinator.factsAnswer(facts, of: shown).rows.map(\.meeting), [fewWords.id, sunday.id], "a meeting with too little speech for a summary counts; the meeting at 0:30 AM today is not of yesterday")
        await coordinator.indexWrites?.value
    }

    func testAskYourMeetingsNamesTheMeetingsAndDaysOfASubjectWithNoModel() async throws {
        summaryAvailability = .unavailable
        func meeting(_ title: String, daysAgo: Int, _ lines: [String], summary: String? = nil) async throws -> MeetingRecord {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo, lines.map { (.them, $0) })
            _ = try await store.update(meeting.id) { $0.title = title }
            if let summary {
                try await store.saveSummary(summary, for: meeting.id)
            }
            return meeting
        }
        let catering = try await meeting("Wedding catering", daysAgo: 20, ["The caterer wants the guest count for Priya's wedding by Friday."], summary: "## Decisions\n- Book the caterer for the wedding.")
        let leak = try await meeting("Kitchen leak", daysAgo: 10, ["The kitchen leak still drips under the sink."])
        let repairs = try await meeting("Repairs", daysAgo: 2, ["Order the kitchen cabinets.", "Fix the bathroom leak.", "The kitchen floor is fine."])
        let risk = try await meeting("Security review", daysAgo: 5, ["The security risk is the old password store."], summary: "## Notes\n- Two planes landed.")
        _ = try await meeting("Security training", daysAgo: 1, ["Everyone does the security training."], summary: "  ## Security risks\n- Nothing new.\n- [Read the notes](https://example.com/kitchen-leak)")
        let family = try await linkedMeeting(daysAgo: 3, [(.them, "We need to arrange catering for Neha's wedding.")], attendees: [MeetingAttendee(name: "Priya Shah", email: "priya@example.com", isMe: false)])
        _ = try await store.update(family.id) { $0.title = "Family dinner" }
        var parking: [MeetingRecord] = []
        for day in 11 ... 16 {
            parking.append(try await meeting("Residents \(day)", daysAgo: day, ["The parking is full again."]))
        }
        let coordinator = makeCoordinator()
        await coordinator.start()
        let day = { (meeting: MeetingRecord) in MeetingLibraryPrompt.day(meeting.startedAt, calendar: .current) }

        let wedding = try await libraryAnswer("When did we talk about Priya's wedding?", in: coordinator)
        XCTAssertEqual(wedding.sentences.map(\.text), ["Meetings that mention Priya's wedding:", "Wedding catering, \(day(catering))"], "an invited Priya and a line on another wedding are no Priya's wedding")
        XCTAssertEqual(wedding.sentences.map(\.summaryOf), [nil, catering.id], "the row opens the summary")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.read.count, 12, "every meeting was read, so a change of any of them clears the answer")
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("topic_meetings"))
        XCTAssertNil(event("meeting_asked")?["provider"], "no model ran")

        let kitchen = try await libraryAnswer("When did we discuss the kitchen leak last?", in: coordinator)
        XCTAssertEqual(kitchen.sentences.map(\.text), ["Meetings that mention the kitchen leak, newest first:", "Kitchen leak, \(day(leak))"], "the newer meeting with the words in two lines is no row, and a link address is no text")
        let leakLines = try await store.savedSegments(of: leak.id)
        let leakCite = try XCTUnwrap(kitchen.sentences.last?.cite)
        XCTAssertEqual(leakCite.line, leakLines[0].id, "with no summary, the row opens the transcript")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.lines[leakCite.line], "Them: The kitchen leak still drips under the sink.", "the link shows its line")

        let kitchenRows = try await libraryAnswer("When did we talk about the kitchen?", in: coordinator)
        XCTAssertEqual(kitchenRows.sentences.map(\.text), ["Meetings that mention the kitchen:", "Kitchen leak, \(day(leak))", "Repairs, \(day(repairs))"], "the title first")
        let repairLines = try await store.savedSegments(of: repairs.id)
        let repairCite = try XCTUnwrap(kitchenRows.sentences.last?.cite)
        XCTAssertEqual(repairCite.line, repairLines[0].id, "the first line with the most words")
        let label = try XCTUnwrap(coordinator.asks.libraryAnswer.map { coordinator.linkText(in: $0) })
        XCTAssertEqual(kitchenRows.sentences.links.compactMap { $0.map(label) }, [leakCite.time, repairCite.time], "the row names the title and the day, so its link does not")

        let security = try await libraryAnswer("When was a security risk discussed?", in: coordinator)
        XCTAssertEqual(security.sentences.map(\.text), ["Meetings that mention a security risk:", "Security review, \(day(risk))"], "a heading of a summary holds no subject, also with spaces before it")

        let parked = try await libraryAnswer("In which meeting did we talk about parking?", in: coordinator)
        XCTAssertEqual(parked.sentences.count, 7)
        XCTAssertEqual(parked.sentences[1].text, "Shows 5 of 6 meetings.")
        XCTAssertEqual(parked.sentences[2].text, "Residents 11, \(day(parking[0]))", "the newest first of equal matches")

        try await coordinator.editTranscript(repairs.id, texts: [repairLines[2].id: "The parking is full."], deleteEmpty: true)
        XCTAssertNil(coordinator.asks.libraryAnswer, "an edited transcript can add a row")

        XCTAssertFalse(coordinator.askLibrary(.question("When did we talk about pricing yesterday?"), in: .all), "a question with a time needs a model")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we talk about parking this morning?"), in: .all), "a part of a day is a time")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we discuss Project X?"), in: .all), "the index keeps no word of one letter, so Project Y would match")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we talk about series a funding?"), in: .all), "only an \"a\" at the start is an article")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we discuss Project 'X'?"), in: .all), "a quoted letter is a word of one letter")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we discuss Project X's budget?"), in: .all), "so is a letter with \"'s\"")
        XCTAssertFalse(coordinator.askLibrary(.question("What date did we discuss for the launch?"), in: .all), "the question asks for a date")
        XCTAssertFalse(coordinator.askLibrary(.question("What date did we mention as the deadline?"), in: .all), "so does this one")
        XCTAssertFalse(coordinator.askLibrary(.question("What date did we discuss moving the release to?"), in: .all), "and this one")
        XCTAssertFalse(coordinator.askLibrary(.question("What date did we mention the launch would happen?"), in: .all), "and one with a verb in its subject")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we discuss leave without pay?"), in: .all), "the index does not keep \"without\"")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we discuss flights from Paris?"), in: .all), "or \"from\"")
        XCTAssertFalse(coordinator.askLibrary(.question("When did we discuss my laptop?"), in: .all), "or \"my\"")
        XCTAssertFalse(coordinator.askLibrary(.question("When was parking first discussed?"), in: .all), "the rows cannot tell the first meeting")
        let unknown = "When did we talk about the plan?"
        XCTAssertTrue(coordinator.askLibrary(.question(unknown), in: .all), "the meetings are read first")
        let refused = await waitUntil { coordinator.asks.needsModel.contains(.all) }
        XCTAssertTrue(refused, "\"planes\" in a summary is no \"plan\", and no model can find other words")
        XCTAssertEqual(coordinator.asks.libraryDraft(in: .all), unknown, "the question goes back to the field")
        await coordinator.indexWrites?.value
    }

    private static func textField(in view: NSView?, placeholder: String) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.placeholderString == placeholder {
            return field
        }
        return view.subviews.lazy.compactMap { textField(in: $0, placeholder: placeholder) }.first
    }

    /// The answer of Ask your meetings to `question`.
    private func libraryAnswer(_ question: String, in coordinator: MeetingCoordinator) async throws -> MeetingAnswer {
        XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) && coordinator.asks.libraryWorking == nil }
        XCTAssertTrue(answered, question)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return try XCTUnwrap(nil, "no answer for \(question)") }
        return text
    }

    func testAskYourMeetingsListsTheOpenActionItemsDueOnADayAndSendsOtherWorkQuestionsToTheModel() async throws {
        let week = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock))
        clock = try XCTUnwrap(Calendar.current.nextDate(after: week.start, matching: DateComponents(hour: 12, weekday: 4), matchingPolicy: .nextTime))
        let standup = try await transcribedMeeting([(.them, "Arjun adds the retry test today.")])
        let dateFormat = DateFormatter()
        dateFormat.locale = Locale(identifier: "en_US_POSIX")
        dateFormat.dateFormat = "EEEE, MMMM d"
        let laterFridayDate = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 16, to: clock))
        let laterFriday = dateFormat.string(from: laterFridayDate)
        dateFormat.dateFormat = "MMMM d"
        let laterFridayDay = dateFormat.string(from: laterFridayDate)
        let todayDay = dateFormat.string(from: clock)
        let nextMonthDay = dateFormat.string(from: try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: clock)))
        dateFormat.dateFormat = "d'th of' MMMM"
        let todayDayFirst = dateFormat.string(from: clock)
        dateFormat.dateFormat = "MMMM d, yyyy"
        let lastWeekDate = dateFormat.string(from: try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -7, to: clock)))
        let twoDaysOn = Calendar.current.component(.day, from: try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 2, to: clock)))
        try await store.saveSummary("""
        ## Action items
        - [ ] Arjun will add the retry test today.
        - [ ] Tom will send the phone models tomorrow.
        - [ ] Tom will ship the build this week.
        - [ ] Priya will book the test lab.
        - [ ] Priya will send the report on Friday next week.
        - [ ] Tom will cut the build time by 20%.
        - [ ] Tom will review today's numbers.
        - [ ] Tom will send Friday's report tomorrow.
        - [ ] Priya will prepare the deck for Friday's review.
        - [ ] Arjun will send the notes today for Friday's review.
        - [ ] Priya will send the contract today or tomorrow.
        - [ ] Arjun will send the slides on Thursday or Friday.
        - [ ] Tom will increase the order by 10 units.
        - [ ] Tom will reduce the backlog by 30.
        - [ ] Priya will send the slides on Thursday the 7th or Friday the 8th.
        - [ ] Priya will send the invoice after Friday.
        - [ ] Tom will send the slides on \(laterFriday).
        - [ ] Tom will send the contract before Friday.
        - [ ] Priya will send the invoice after the 15th.
        - [ ] Arjun will send the plan on Monday or \(laterFridayDay).
        - [ ] Tom will review the notes from Friday.
        - [ ] Lena will check the \(nextMonthDay) numbers.
        - [ ] Priya will submit the application on \(todayDay) or \(nextMonthDay).
        - [ ] Priya cuts the price by 10 and tells the client.
        - [ ] Tom will send the report today or next week.
        - [ ] Lena will review the \(todayDay)th numbers.
        - [ ] Tom will reduce the backlog by ten.
        - [ ] Tom will send the report today, then follow up next week.
        - [ ] Priya will send the report on Friday or next week.
        - [ ] Lena will check the \(todayDayFirst) figures.
        - [ ] Tom will cap the ticket price at 10.
        - [ ] Priya will pay the invoice that was due on \(lastWeekDate).
        - [ ] Arjun will chase the payment that was due last Friday.
        - [ ] Lena will review the proposal discussed on Monday.
        - [ ] Tom will travel on \(todayDay)-\(twoDaysOn).
        - [ ] Lena will review the Monday sales figures.
        - [ ] Tom will follow up on the feedback received today.
        - [ ] Tom will send the proposal by Friday and follow up next week.
        - [ ] Arjun will send the recording of this morning's call.
        - [ ] Priya will send the deck by Friday with the notes.
        """, for: standup.id)
        let modelQuestions = ["What do we have to do about the retry test?", "What did I promise Tom and Priya?", "What follow-ups does Tom need from me?",
                              "Which of the tasks I promised are completed?", "Which of my tasks are complete?", "What have I assigned to Tom?", "What tasks has Tom assigned to me?",
                              "Which open tasks are not mine?", "What does everyone but Priya have to do?", "What are my action items from this meeting?", "What should I do about shipping?",
                              "What is still pending for the release?", "Which tasks are not assigned to me?", "What is not due today?", "What do I need to send today?",
                              "What is due tomorrow morning?", "What tasks have I assigned?", "What are my action items from the team meeting?",
                              "Which tasks are not due yet?", "What are the action items from Tom's meeting?", "What do I need to sign today?", "Which tasks are assigned to my team?",
                              "Which tasks are not yet due?", "What do I need to do for Tom?", "What are the action items from Tom's release sync?",
                              "Which tasks has nobody picked up yet?", "What does Tom need to do for me?", "What do Tom and I have to do together?", "What do I need to do before Friday's meeting?",
                              "What tasks does Tom need me to handle?", "What tasks are due by this Friday?", "What tasks are due after today's meeting?", "Which tasks haven't I started yet?",
                              "What did Tom promise me?", "What's due?", "What are the action items from my release sync?", "Which tasks are done and which are not done?",
                              "What do we need to do for Tom?", "What do I need to do at the end of the day?",
                              "Get me all open tasks.", "Which of Tom's tasks haven't I done yet?", "What is due at the end of the week?",
                              "What are my action items from the release syncs this week?", "What do I need to take care of this week?",
                              "What did I promise to do today?", "What did I agree to do this week?", "What are my open tasks from the Monday meetings?"]
        await summaryModel.answerQuestions(with: Array(repeating: "Arjun adds the retry test today [1 00:15].", count: modelQuestions.count))
        let coordinator = makeCoordinator()
        await coordinator.start()

        let today = try await openWork("What is due today?", in: coordinator)

        XCTAssertEqual(MeetingOpenWorkText.heading(today.ask.work), "Open action items due today")
        XCTAssertEqual(today.list.rows.map(\.row.item.text), ["Arjun will add the retry test today."], "not the item due tomorrow; today's numbers, this morning's call, the day of a past act, the items with two due days, 10 units, 30, before Friday, after or from a day, a weekday with another date and two dates give no due day")
        XCTAssertEqual(today.list.rows.first?.due?.start, Calendar.current.startOfDay(for: clock))
        XCTAssertEqual(MeetingOpenWorkText.lines(today.ask.work, list: today.list, shownRows: 20), [
            "From the summary of 1 meeting.",
            "33 open items do not give a due day. They can be due today.",
        ])

        let thisWeek = try await openWork("What does Tom have to do this week?", in: coordinator)
        XCTAssertEqual(thisWeek.list.rows.map(\.row.item.text), ["Tom will send the phone models tomorrow.", "Tom will ship the build this week.", "Tom will send Friday's report tomorrow."])
        let byFriday = try await openWork("What is due by Friday?", in: coordinator)
        let beforeFriday = try await openWork("What is due before Friday?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.heading(beforeFriday.ask.work), "Open action items due before Friday")
        XCTAssertEqual(byFriday.list.rows.map(\.row.item.text), beforeFriday.list.rows.map(\.row.item.text) + ["Priya will prepare the deck for Friday's review.", "Priya will send the deck by Friday with the notes."], "before Friday leaves out Friday")
        let assignedDue = try await openWork("What was assigned to Priya that is due on Friday?", in: coordinator)
        XCTAssertEqual(assignedDue.list.rows.map(\.row.item.text), ["Priya will prepare the deck for Friday's review.", "Priya will send the deck by Friday with the notes."], "due on Friday is a due day, not the meetings of last Friday")
        let notDone = try await openWork("Which tasks haven't I done yet?", in: coordinator)
        XCTAssertEqual(notDone.list.rows, [], "the user's open items, not everyone's")
        let endOfWeek = try await openWork("What is due by the end of the week?", in: coordinator)
        XCTAssertEqual(endOfWeek.list.rows.map(\.row.item.text), ["Arjun will add the retry test today.", "Tom will send the phone models tomorrow.", "Tom will ship the build this week.", "Tom will send Friday's report tomorrow.", "Priya will prepare the deck for Friday's review.",
                                                             "Priya will send the deck by Friday with the notes."],
                       "a due day, not the meetings of this week")
        let nextWeek = try await openWork("What is due next week?", in: coordinator)
        XCTAssertEqual(nextWeek.list.rows.map(\.row.item.text), ["Priya will send the report on Friday next week."], "not the Monday sales figures, and not a Friday with next week in another clause")

        let promisedToday = try await openWork("What did I promise today?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.heading(promisedToday.ask.work), "Your open action items from today’s meetings", "a time after \"promise\" picks the meetings")
        let promisedByFriday = try await openWork("What did I promise to do by Friday?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.heading(promisedByFriday.ask.work), "Your open action items due by Friday", "\"by\" names a due day")
        let lastWeek = try await openWork("What are my action items from last week?", in: coordinator)
        XCTAssertEqual(lastWeek.list.meetingCount, 0)
        XCTAssertEqual(MeetingOpenWorkText.noMeetings(lastWeek.ask.work, list: lastWeek.list), "You have no meetings from last week.")
        let twoDays = try await libraryAnswer("What are my action items from yesterday and today?", in: coordinator)
        XCTAssertEqual(twoDays.sentences.map(\.text), [
            "Found no listed action items of yours in the summary of 1 meeting from yesterday or today.",
            "1 action item does not say who does it. It can be yours.",
        ], "Open action items takes one day, and the list of one kind reads the two days")
        var kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [])

        for question in modelQuestions {
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("the model answers a work question that the list cannot: \(question)") }
            XCTAssertEqual(text.sentences.map(\.text), ["Arjun adds the retry test today."])
        }
        kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, Array(repeating: .answer, count: modelQuestions.count))

        try await coordinator.rename(standup.id, to: "Weekly Tasks")
        let arjunToday = try await openWork("What are Arjun's tasks today?", in: coordinator)
        XCTAssertEqual(arjunToday.list.rows.map(\.row.item.text), ["Arjun will add the retry test today."], "a work noun in a title does not make today a meeting day")
        let tomThisWeek = try await openWork("What are Tom's tasks this week?", in: coordinator)
        XCTAssertEqual(tomThisWeek.list.rows.map(\.row.item.text), thisWeek.list.rows.map(\.row.item.text))
    }

    func testAskYourMeetingsListsTheComingDeadlinesNearestFirstWithNoModel() async throws {
        let week = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock))
        clock = try XCTUnwrap(Calendar.current.nextDate(after: week.start, matching: DateComponents(hour: 12, weekday: 4), matchingPolicy: .nextTime))
        let lastWeek = try await transcribedMeeting(daysAgo: 7)
        let monday = try await transcribedMeeting(daysAgo: 2)
        let today = try await transcribedMeeting()
        try await store.saveSummary("""
        ## Action items
        - [ ] Priya will send the deck by Friday.
        - [ ] Tom will ship the build next week.
        - [x] Lena will book the hall.
        """, for: lastWeek.id)
        try await store.saveSummary("""
        ## Action items
        - [ ] Tom will send the invoice today.
        """, for: monday.id)
        try await store.saveSummary("""
        ## Action items
        - [ ] Lena will book the room on Friday next week.
        - [ ] Tom will send the phone models tomorrow.
        - [ ] Arjun will add the retry test today.
        - [ ] Priya will book the test lab.
        - [x] Tom will send the invoice tomorrow.
        - [ ] Lena will ask Nina about Friday at five.
        - [ ] Arjun will ask Nina about the first draft by Friday.
        - [ ] Lena will ask Nina about Friday’s launch tomorrow.
        """, for: today.id)
        await summaryModel.answerQuestions(with: Array(repeating: "Arjun adds the retry test today [1 00:15].", count: 3))
        let coordinator = makeCoordinator()
        await coordinator.start()

        let coming = try await openWork("Any deadlines coming up?", in: coordinator)

        XCTAssertEqual(MeetingOpenWorkText.heading(coming.ask.work), "Open action items due from today on")
        XCTAssertEqual(coming.list.rows.map(\.row.item.text), [
            "Arjun will add the retry test today.",
            "Tom will send the phone models tomorrow.",
            "Lena will ask Nina about Friday’s launch tomorrow.",
            "Arjun will ask Nina about the first draft by Friday.",
            "Tom will ship the build next week.",
            "Lena will book the room on Friday next week.",
        ], "nearest due day first; next week of last week's meeting is this week; not the passed days, the checked item, or a day right after \"about\"")
        XCTAssertEqual(MeetingOpenWorkText.lines(coming.ask.work, list: coming.list, shownRows: 20), [
            "From the summaries of 3 meetings.",
            "2 open items give a due day before today.",
            "2 open items do not give a due day. They can be due from today on.",
        ])
        let next = try await openWork("When is the next deadline?", in: coordinator)
        XCTAssertEqual(next.list.rows, coming.list.rows)
        let tomThisWeek = try await openWork("Tom's deadlines this week?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.heading(tomThisWeek.ask.work), "Tom’s open action items due from today to the end of this week")
        XCTAssertEqual(tomThisWeek.list.rows.map(\.row.item.text), ["Tom will send the phone models tomorrow.", "Tom will ship the build next week."], "not Monday's item, and not the items of others")
        XCTAssertEqual(tomThisWeek.list.overdue, 1)
        let across = try await openWork("What are Tom's tasks across all meetings from last week?", in: coordinator)
        XCTAssertEqual(across.list.rows.map(\.row.item.text), ["Tom will ship the build next week."], "\"all\" of the meetings asks for no done items")
        let stillOpen = try await openWork("Which tasks from last week are still open?", in: coordinator)
        XCTAssertEqual(stillOpen.list.rows.map(\.row.item.text), ["Priya will send the deck by Friday.", "Tom will ship the build next week."])
        let allLastWeek = try await libraryAnswer("List all action items from last week", in: coordinator).sentences.map(\.text)
        XCTAssertEqual(allLastWeek.count, 5, "a heading, the meeting and its 3 items: \(allLastWeek)")
        XCTAssertEqual(allLastWeek.first, "Action items in the summary of 1 meeting from last week:")
        XCTAssertTrue(allLastWeek.contains("Lena will book the hall (done)."), "\"all\" with a time of meetings keeps the done items: \(allLastWeek)")
        let mine = try await openWork("What are my upcoming deadlines this week?", in: coordinator)
        XCTAssertEqual(MeetingOpenWorkText.heading(mine.ask.work), "Your open action items due from today to the end of this week")
        var kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [])

        for question in ["What deadlines did we set last week?", "What are my deadlines for Tom?", "What are our deadlines for Tom?"] {
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
            XCTAssertTrue(answered, question)
            guard case .answer = coordinator.asks.libraryAnswer?.content else { return XCTFail("a time that is over or two parties go to the model: \(question)") }
        }
        kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, Array(repeating: [.topic, .searchWords, .answer], count: 3).flatMap { $0 })

        _ = try await transcribedMeeting(status: .noSpeech, daysAgo: 1, [(.them, "Hi.")])
        try await store.saveSummary(" \n", for: monday.id)
        let relaunched = makeCoordinator()
        await relaunched.start()
        let yesterday = try await openWork("Tom's tasks from yesterday", in: relaunched)
        XCTAssertEqual(yesterday.list.meetingCount, 1, "a meeting with too little speech is a meeting of yesterday, as in the kind lists")
        XCTAssertEqual(MeetingOpenWorkText.lines(yesterday.ask.work, list: yesterday.list, shownRows: 20), ["No summary was read for 1 meeting."])
        let blank = try await openWork("What are Tom's tasks from Monday?", in: relaunched)
        XCTAssertEqual(MeetingOpenWorkText.lines(blank.ask.work, list: blank.list, shownRows: 20), ["No summary was read for 1 meeting."], "a summary with no text is not read")
    }

    func testAskYourMeetingsAboutNoSubjectReadsTheSummariesOfTheNewestMeetings() async throws {
        clock = Calendar.current.startOfDay(for: clock).addingTimeInterval(12 * 3_600)
        var meetings: [MeetingRecord] = []
        for daysAgo in Array(1 ... 10) + [20] {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo, [(.them, "We ship the Android release \(daysAgo)."), (.you, "Thanks, that is all.")])
            meetings.append(meeting)
            if daysAgo != 2 {
                try await store.saveSummary("## Action items\n- Tom tests phone \(daysAgo).", for: meeting.id)
            }
        }
        _ = try await store.update(meetings[10].id) { $0.title = "Weekly update" }
        await summaryModel.nameTopic("none")
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, replies, read) in [
            ("What should I focus on first?", ["Tom tests phone 1 [1]."], 0 ..< 10),
            ("Any updates?", ["Tom tests phone 1 [1]."], 0 ..< 10),
            ("Any feedback for me yesterday?", ["Tom tests phone 1 [00:15]."], 0 ..< 1),
            ("Which tasks were due yesterday?", ["Tom tests phone 1 [1]."], 0 ..< 10),
            ("Which tasks were due yesterday or today?", ["Tom tests phone 1 [1]."], 0 ..< 10),
            ("In yesterday's call, what did we say was due yesterday?", ["Tom tests phone 1 [00:15]."], 0 ..< 1),
            ("Which problems are still open from last month?", ["Tom tests phone 1 [1]."], 0 ..< 11),
            ("Did anything slip?", ["Your meetings do not say.", "The Android release 1 ships [1 00:15]."], 0 ..< 11),
            ("Did anything slip in December?", ["Tom tests phone 1 [1]."], 0 ..< 11),
            ("Did anything slip during May?", ["Tom tests phone 1 [1]."], 0 ..< 11),
            ("Anything new since last month?", ["Tom tests phone 1 [1]."], 0 ..< 11),
            ("Was haben wir beschlossen?", ["Tom tests phone 1 [1]."], 0 ..< 11),
            ("What is next after the break?", ["Tom tests phone 1 [1]."], 0 ..< 8),
        ] as [(String, [String], Range<Int>)] {
            if question.contains("break") { clock += 30 * 86_400 }
            await summaryModel.answerQuestions(with: replies)
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set(meetings[read].map(\.id)), question)
            guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail(question) }
            XCTAssertEqual(text.sentences.map { $0.cite?.meetingID ?? $0.summaryOf }, [meetings[0].id], question)
        }
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        let first = try XCTUnwrap(zip(kinds, inputs).first { $0.0 == .answer }?.1)
        XCTAssertEqual(first.components(separatedBy: "We ship the Android release").count, 2, "only the meeting with no summary shows its lines")
        XCTAssertTrue(first.contains("Others: We ship the Android release 2."))
    }

    func testAskYourMeetingsShowsTheDateOfADayWordOfAnOlderMeeting() async throws {
        clock = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        let badge = try await transcribedMeeting(daysAgo: 2, [(.them, "Meera has the badge."), (.you, "Thanks, that is all.")])
        try await store.saveSummary("## Action items\n- Meera brings the badge tomorrow.", for: badge.id)
        let deck = try await transcribedMeeting(daysAgo: 3, [(.them, "Please send the pitch deck tomorrow."), (.you, "Thanks, that is all.")])
        for meeting in [badge, deck] {
            _ = try await store.update(meeting.id) { $0.endedAt = $0.startedAt.addingTimeInterval(1_800) }
        }
        let notes = try await transcribedMeeting(daysAgo: 0, [(.them, "Lena has the notes."), (.you, "Thanks, that is all.")])
        try await store.saveSummary("## Action items\n- Lena sends the notes tomorrow.", for: notes.id)
        await summaryModel.nameTopic("none")
        await summaryModel.answerQuestions(with: [
            """
            - Lena sends the notes tomorrow [1].
            - Meera brings the badge Thu 14 Jan [2].
            - They asked you to send the pitch deck Wed 13 Jan [3 00:15].
            """,
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who brings the badge, sends the notes and sends the deck?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let inputs = await summaryModel.inputs
        let input = try XCTUnwrap(inputs.last)
        XCTAssertTrue(input.contains("Summary:\n## Action items\n- Meera brings the badge Thu 14 Jan."), "a summary of an older day")
        XCTAssertTrue(input.contains("Others: Please send the pitch deck Wed 13 Jan."), "a line of an older day")
        XCTAssertTrue(input.contains("Summary:\n## Action items\n- Lena sends the notes tomorrow.\n"), "a meeting of today keeps its words")
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID ?? $0.summaryOf }, [notes.id, badge.id, deck.id], "a sentence with the date keeps its link")
        XCTAssertEqual(text.sentences.map(\.text), [
            "Lena sends the notes tomorrow.",
            "Meera brings the badge Thu 14 Jan.",
            "They asked you to send the pitch deck Wed 13 Jan.",
        ])
    }

    func testAskYourMeetingsKeepsTheDateOfADayWordThatAnswersTheQuestion() async throws {
        clock = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        let badge = try await transcribedMeeting(daysAgo: 2, [(.them, "Meera has the badge."), (.you, "Thanks, that is all.")])
        try await store.saveSummary("## Action items\n- Meera brings the badge tomorrow.", for: badge.id)
        let deck = try await transcribedMeeting(daysAgo: 3, [(.them, "Please send the pitch deck tomorrow."), (.you, "Thanks, that is all.")])
        for meeting in [badge, deck] {
            _ = try await store.update(meeting.id) { $0.endedAt = $0.startedAt.addingTimeInterval(1_800) }
        }
        await summaryModel.nameTopic("none")
        await summaryModel.answerQuestions(with: ["- Meera brings the badge on Thursday, January 14th [1].\n- Send the pitch deck Wed 13 Jan [2 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When does Meera bring the badge, and when should I send the pitch deck?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["Meera brings the badge on Thursday, January 14th.", "Send the pitch deck Wed 13 Jan."], "the date, in either form, is the word that each sentence shares with its source")
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID ?? $0.summaryOf }, [badge.id, deck.id])
    }

    func testAskYourMeetingsWithOneOlderMeetingShowsTheDateOfADayWord() async throws {
        clock = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        let deck = try await transcribedMeeting(daysAgo: 3, [(.them, "Please send the pitch deck tomorrow."), (.you, "Thanks, that is all.")])
        _ = try await store.update(deck.id) { $0.endedAt = $0.startedAt.addingTimeInterval(1_800) }
        await summaryModel.answerQuestions(with: ["On Wednesday, January 13th."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When should I send the pitch deck?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let inputs = await summaryModel.inputs
        let input = try XCTUnwrap(inputs.last)
        XCTAssertTrue(input.contains("Please send the pitch deck Wed 13 Jan."), "the page's request of an older meeting")
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["On Wednesday, January 13th."])
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [deck.id], "the date is the word that the sentence shares with its line")
    }

    func testAskYourMeetingsWritesARecapOnlyForAQuestionAboutEverything() async throws {
        // Midday of the fourth day of the week, so 2 days ago is this week,
        // whatever day the week starts on.
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        // Two summaries fill the room of a recap. Of another question, one
        // fills the share of the summaries.
        var meetings: [MeetingRecord] = []
        for (daysAgo, fact) in [(1, "Priya signs the lease."), (2, "The van costs 900 dollars."), (20, "Dana paints the office.")] {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo)
            try await store.saveSummary("## Overview\n\(fact)\n\(words(1 ... 1_000))", for: meeting.id)
            meetings.append(meeting)
        }
        await summaryModel.nameTopic("none")
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, wanted, requests, item, linked, coverage) in [
            ("What happened?", "Summary", [MeetingSummaryRequest.Kind.wanted, .recap], "- Meeting 2:", 2, "Covers 2 of 3 meetings."),
            ("Catch me up on this weeks meetings.", "summary", [.wanted, .recap], "- Meeting 2:", 2, nil),
            ("What did we talk about last months?", "summary", [.topic, .wanted, .recap], "- Meeting 2:", 2, "Covers 2 of 3 meetings."),
            ("Was ist passiert?", "summary", [.topic, .wanted, .recap], "- 2:", 2, "Covers 2 of 3 meetings."),
            ("Anything new?", "decisions", [.wanted, .searchWords, .answer], nil, 1, nil),
            ("What happened, in two sentences?", "summary", [.topic, .wanted, .recap], nil, 2, nil),
            ("What happened so far?", nil, [.wanted, .searchWords, .answer], nil, 1, nil),
        ] {
            if let wanted { await summaryModel.nameWanted(wanted) } else { await summaryModel.failWords(with: .timeout) }
            let second = item ?? "-", first = second.replacingOccurrences(of: "2", with: "1")
            await summaryModel.answerQuestions(with: ["\(first) Priya signs the lease [1].\n\(second) The van costs 900 dollars [2]."])
            let before = await summaryModel.kinds.count
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            let kinds = Array(await summaryModel.kinds.dropFirst(before))
            XCTAssertEqual(kinds, requests, question)
            let inputs = Array(await summaryModel.inputs.dropFirst(before))
            let short = zip(kinds, inputs).first { $0.0 == .wanted }?.1 ?? ""
            XCTAssertTrue(short.hasSuffix("\n\nQuestion: \(question)\nWants:"), "examples before \(question)")
            let input = inputs.last ?? ""
            XCTAssertEqual(input.contains("one list item for each meeting"), item != nil, question)
            XCTAssertEqual(input.contains("as in \"- 2:\""), item == "- 2:", question)
            XCTAssertEqual(input.contains("in the language of this question: \"\(question)\""), item == "- 2:", question)
            guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail(question) }
            XCTAssertEqual(text.sentences.first?.text, item == nil ? "Priya signs the lease." : "Release sync: Priya signs the lease.", question)
            XCTAssertEqual(text.sentences.compactMap(\.summaryOf), meetings.prefix(linked).map(\.id), question)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.coverage, coverage, question)
        }
    }

    func testARecapReadsTheLinesOfAMeetingWithNoSummaryAfterThirtySummaries() async throws {
        for daysAgo in 1 ... 30 {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo)
            try await store.saveSummary("Dana paints office \(daysAgo).", for: meeting.id)
        }
        let unsummarized = try await transcribedMeeting(daysAgo: 31)
        await summaryModel.nameWanted("summary")
        await summaryModel.answerQuestions(with: ["- Meeting 1: Dana paints office 1 [1].\n- Meeting 31: You ship the Android release next week [31 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What happened in the last 40 days?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(answer) = coordinator.asks.libraryAnswer?.content else { return XCTFail("no answer") }
        XCTAssertEqual(answer.sentences.count, 2)
        XCTAssertEqual(answer.sentences.last?.cite?.meetingID, unsummarized.id)
    }

    func testALongRecapAsksAModelThatMixesUpMeetingsAboutAFewAtATime() async throws {
        summaryModel = GatedSummaryModel(mixesUpMeetings: true)
        var meetings: [MeetingRecord] = []
        for daysAgo in 1 ... 10 {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo)
            try await store.saveSummary("Dana paints office \(daysAgo).", for: meeting.id)
            meetings.append(meeting)
        }
        await summaryModel.nameWanted("Answer: Yes.")
        await summaryModel.answerQuestions(with: [
            "- Meeting 1: Dana paints office 1 [1].\n- Meeting 8: Dana paints office 8 [8].\nYour meetings do not say [9].",
            "- Meeting 1: Dana paints office 9 [1].\n- Meeting 2: Dana paints office 10 [2].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What happened in the last 20 days?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.wanted, .recap, .recap])
        let short = await summaryModel.inputs.first
        XCTAssertEqual(short, "Question: What happened?\nAnswer:", "no examples")
        guard case let .answer(answer) = coordinator.asks.libraryAnswer?.content else { return XCTFail("no answer") }
        XCTAssertEqual(answer.sentences.map(\.summaryOf), [0, 7, 8, 9].map { meetings[$0].id })
        XCTAssertEqual(coordinator.asks.libraryAnswer?.coverage, "Covers 4 of 10 meetings.")

        await summaryModel.answerQuestions(with: ["The notes do not mention what else Dana paints [1].", "- Meeting 1: Dana paints office 9 [1]."])
        XCTAssertTrue(coordinator.askLibrary(.question("What happened in the last 15 days?"), in: .all))
        let again = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("What happened in the last 15 days?") }
        XCTAssertTrue(again)
        guard case let .answer(rest) = coordinator.asks.libraryAnswer?.content else { return XCTFail("no answer") }
        XCTAssertEqual(rest.sentences.map(\.summaryOf), [meetings[8].id], "a part that refuses adds nothing")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set(meetings.map(\.id)), "a change of a meeting of that part removes the answer too")

        await summaryModel.answerQuestions(with: ["Your meetings do not say.", "Your meetings do not say.", "Your meetings do not say."])
        XCTAssertTrue(coordinator.askLibrary(.question("What happened in the last 16 days?"), in: .all))
        let refused = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("What happened in the last 16 days?") }
        XCTAssertTrue(refused)
        let last = await summaryModel.kinds.suffix(4)
        XCTAssertEqual(last, [.recap, .recap, .searchWords, .recap], "each part, then the lines that the question finds")
        XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set(meetings.map(\.id)), "also when each part refuses")
    }

    func testARecapOfAFewMeetingsIsTheItemsOfTheirSummariesForAModelThatMixesUpMeetings() async throws {
        summaryModel = GatedSummaryModel(mixesUpMeetings: true)
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        let hiring = try await transcribedMeeting(daysAgo: 7)
        try await store.saveSummary("""
        ## Overview
        You talked about the new team.

        ## Decisions
        - Hire one tester.

        ## Action items
        - [ ] Tom and you will do the interviews.
        """, for: hiring.id)
        let launch = try await transcribedMeeting(daysAgo: 8)
        try await store.saveSummary("## Action items\n- [x] Priya will send the deck.", for: launch.id)
        await summaryModel.nameWanted("Answer: Yes.")
        let coordinator = makeCoordinator()
        await coordinator.start()

        let recap = try await libraryAnswer("What happened last week?", in: coordinator)

        XCTAssertEqual(recap.sentences.map(\.text), [
            "Decisions and action items in the summaries of 2 meetings from last week:",
            "Release sync", "Decisions", "Hire one tester.", "Action items", "Tom and you will do the interviews.",
            "Release sync", "Action items", "Priya will send the deck (done).",
        ])
        XCTAssertEqual(recap.sentences.compactMap(\.summaryOf), [hiring.id, launch.id])
        var kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.wanted], "the model does not write who does what")

        let newest = try await libraryAnswer("What did I miss?", in: coordinator)

        XCTAssertEqual(newest.sentences.first?.text, "Decisions and action items in the summaries of your 2 newest meetings:")

        let named = try await libraryAnswer("What happened in the last 10 days?", in: coordinator)

        XCTAssertTrue(named.sentences.first?.text.hasPrefix("Decisions and action items in the summaries of 2 meetings from ") == true, named.sentences.first?.text ?? "")

        await summaryModel.nameTopic("none")
        for question in ["What happened since yesterday?", "What happened late last week?", "Summary and updates from last week", "What topics came up last week?"] {
            await summaryModel.answerQuestions(with: ["- Meeting 1: Hire one tester [1].\n- Meeting 2: Priya will send the deck [2]."])

            let written = try await libraryAnswer(question, in: coordinator)

            XCTAssertEqual(written.sentences.map(\.summaryOf), [hiring.id, launch.id], "the saved items do not answer \(question)")
        }

        let painting = try await transcribedMeeting(daysAgo: 6)
        let hidden = [
            "a meeting with no item": "## Overview\nDana paints the office.",
            "what a stand-up names as done": "## Done\n- Dana painted the office.\n\n## Next\n- [ ] Dana will paint the kitchen.",
        ]
        for (content, summary) in hidden {
            try await store.saveSummary(summary, for: painting.id)
            await summaryModel.answerQuestions(with: ["- Meeting 1: Dana paints the office [1].\n- Meeting 2: Hire one tester [2]."])
            let relaunched = makeCoordinator()
            await relaunched.start()
            let before = await summaryModel.kinds.count

            let written = try await libraryAnswer("What happened last week?", in: relaunched)

            XCTAssertEqual(written.sentences.map(\.summaryOf), [painting.id, hiring.id], "the list would hide \(content)")
            kinds = await summaryModel.kinds
            XCTAssertEqual(kinds.dropFirst(before), [.wanted, .recap])
        }
    }

    func testAskYourMeetingsForAReportOfATimeReadsOnlyTheMeetingsOfThatTime() async throws {
        // A Friday.
        clock = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        var meetings: [Int: MeetingRecord] = [:]
        for daysAgo in [1, 4, 10, 15, 20, 40, 75, 380] {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo, [(.them, "We ship the Android release \(daysAgo)."), (.you, "Thanks, that is all.")])
            try await store.saveSummary("## Action items\n- Tom tests phone \(daysAgo).", for: meeting.id)
            meetings[daysAgo] = meeting
        }
        meetings[100] = try await linkedMeeting(daysAgo: 100, [(.them, "We ship the Android release 100."), (.you, "Thanks, that is all.")], attendees: [
            MeetingAttendee(name: "Sam Rivera", email: "sam@example.com", isMe: true), MeetingAttendee(name: "April Lane", email: "april@northwind.dev", isMe: false),
        ])
        await summaryModel.nameTopic("none")
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, asked, read) in [
            ("What came up in December?", "What came up?", [15, 20, 40]),
            ("What came up in Decembr?", "What came up?", [15, 20, 40]),
            ("Outcomes since 31 December", "Outcomes", [1, 4, 10, 15]),
            ("What happened after 25 December?", "What happened?", [1, 4, 10, 15, 20]),
            ("What did we decide before December?", "What did we decide?", [75, 100, 380]),
            ("Recap of 5 January, please", "Recap, please", [10]),
            ("Summarize December in one paragraph", "What did we discuss, in one paragraph?", [15, 20, 40]),
            ("What came up between 1 and 10 November?", "What came up?", [75]),
            ("Summarize late December", "What did we discuss?", [15, 20]),
            ("What did we discuss in Q4?", "What did we discuss?", [15, 20, 40, 75, 100]),
            ("Outcomes from 2025", "Outcomes", [380]),
            ("Issues from last quarter", "Issues", [15, 20, 40, 75, 100]),
            ("What did we talk about two months ago?", "What did we talk about?", [75]),
            ("Notes from the last 10 days", "Notes", [1, 4]),
            ("Todos over the last 10 days", "Todos", [1, 4]),
            ("What did we settle on Monday?", "What did we settle?", [4]),
            ("Topics last Monday", "Topics", [4]),
            ("What happened in the week of 16 January?", "What happened?", [1, 4]),
            ("Which prices did the others mention in December?", "Which prices did the others mention?", [15, 20, 40]),
            ("2026-12-06", "What did we discuss?", [40]),
            ("Notes from April", "Notes from April", [100]),
            ("What did we earn in December?", "What did we earn in December?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("Which tasks from December are done?", "Which tasks from December are done?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("Did we do any tasks from December?", "Did we do any tasks from December?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("Did we do anything from the December meeting?", "Did we do anything from the December meeting?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("What changed since the end of December?", "What changed since the end of December?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("What came up after mid December?", "What came up after mid December?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("What did we decide before the end of December?", "What did we decide before the end of December?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("What did we decide on Friday?", "What did we decide on Friday?", [1, 4, 10, 15, 20, 40, 75, 100]),
            ("What are the topics on Monday?", "What are the topics on Monday?", [1, 4, 10, 15, 20, 40, 75, 100]),
            ("What happened before 0001-01-01?", "What happened before 0001-01-01?", [1, 4, 10, 15, 20, 40, 75, 100]),
            ("What did we discuss from December to January?", "What did we discuss from December to January?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("What did we have to finish by Monday?", "What did we have to finish by Monday?", [1, 4, 10, 15, 20, 40, 75, 100]),
            ("What have we agreed to do in March?", "What have we agreed to do in March?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("What are my tasks this quarter?", "What are my tasks this quarter?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("What are my tasks on 15 January?", "What are my tasks on 15 January?", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
            ("Notes from the meeting before Christmas", "Notes from the meeting before Christmas", [1, 4, 10, 15, 20, 40, 75, 100, 380]),
        ] {
            await summaryModel.answerQuestions(with: [read.count == 1 ? "You ship the Android release \(read[0]) [00:15]." : "Tom tests phone \(read[0]) [1]."])
            let requests = await summaryModel.kinds.count
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set(read.compactMap { meetings[$0]?.id }), question)
            let input = await summaryModel.inputs.last ?? ""
            XCTAssertTrue(input.contains("Question: \(asked)\n"), input)
            let kinds = await summaryModel.kinds.dropFirst(requests)
            XCTAssertTrue(asked == question || !kinds.contains(.topic), "a report of a time has no subject: \(question)")
        }

        await summaryModel.answerQuestions(with: ["Your meetings do not say.", "The Android release 15 ships [1 00:15]."])
        XCTAssertTrue(coordinator.askLibrary(.question("Any news from December?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("Any news from December?") }
        XCTAssertTrue(answered)
        let lines = await summaryModel.inputs.last ?? ""
        XCTAssertEqual([1, 4, 10, 15, 20, 40, 75, 100, 380].filter { lines.contains("Android release \($0).") }, [15, 20, 40], "after a refusal, only the lines of December")
    }

    func testAskYourMeetingsInAnotherLanguageReadsTheMeetingsOfItsTimeByItsEnglishText() async throws {
        // A Friday.
        clock = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        var meetings: [Int: MeetingRecord] = [:]
        for daysAgo in [1, 4, 10, 15, 20, 40, 75, 380] {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo, [(.them, "We ship the Android release \(daysAgo)."), (.you, "Thanks, that is all.")])
            try await store.saveSummary("## Action items\n- Tom tests phone \(daysAgo).", for: meeting.id)
            meetings[daysAgo] = meeting
        }
        let all = [1, 4, 10, 15, 20, 40, 75, 380]
        await summaryModel.nameTopic("none")
        let coordinator = makeCoordinator()
        await coordinator.start()

        let withoutTime = ["¿Qué decidimos el 5 de enero?": "¿Qué decidimos?", "¿Qué decidimos el martes 5 de enero?": "¿Qué decidimos?", "Was ist letzte Woche passiert?": "Was ist passiert?", "Und letzte Woche?": "Und letzte Woche?", "¿Qué decidimos el 5 de enero por la mañana?": "¿Qué decidimos el 5 de enero por la mañana?"]
        // The English text of the model, nil for no request, and the meetings read.
        for (question, english, read) in [
            ("Was haben wir im Dezember entschieden?", "What did we decide in December?", [15, 20, 40]),
            ("pichhle mahine kya decide hua?", "What was decided last month?", [15, 20, 40]),
            ("Qu'avons-nous décidé en décembre ?", "What did we decide in December?", [15, 20, 40]),
            ("दिसंबर में क्या तय हुआ?", "What did we decide in December?", [15, 20, 40]),
            ("Was haben wir seit letztem Freitag beschlossen?", "What did we decide since last Friday?", [1, 4]),
            ("pichhle shukravar se kya decide hua?", "What did we decide since last Friday?", [1, 4]),
            ("¿Qué decidimos el 5 de enero?", "What did we decide on 5 January?", [10]),
            ("¿Qué decidimos el martes 5 de enero?", "What did we decide on Tuesday 5 January?", [10]),
            ("Was ist letzte Woche passiert?", "What happened last week?", [10]),
            ("Und letzte Woche?", "And last week?", [10]),
            ("¿Qué decidimos el 5 de enero por la mañana?", "What did we decide on 5 January?", [10]),
            ("¿Qué acordamos el 5 de enero?", "What did we agree on 6 January?", all),
            ("December aur pichhle hafte kya hua?", "What happened in December and last week?", all),
            ("¿Qué decidimos el viernes 5 de enero?", nil, all),
            ("Was ist seit letztem Monat passiert?", nil, all),
            ("Was haben wir vor Dezember entschieden?", nil, all),
            ("Qu'avons-nous décidé le 05/01/26 ?", nil, all),
            ("¿Qué decidimos del 5 al día 9 de enero?", nil, all),
            ("Qu'avons-nous décidé le mardi 05/01/26 ?", nil, all),
            ("¿Qué decidimos en enero del año pasado?", nil, all),
            ("Can you tell me what we decided about the Mardi Gras campaign?", nil, all),
            ("What did Diya say about the Mardi Gras campaign?", nil, all),
            ("What's the plan for Mardi Gras?", nil, all),
            ("Notes from the Tuesday SE sync", nil, all),
            ("Was haben wir vor letzter Woche entschieden?", nil, all),
            ("december ke pehle kya decide hua?", nil, all),
            ("Qu’avons-nous décidé en janvier l’an dernier ?", nil, all),
            ("What did Sam say on 3 November?", nil, all),
            ("What did we decide about the Mardi Gras campaign?", nil, all),
        ] {
            await summaryModel.translate(to: english ?? "")
            await summaryModel.answerQuestions(with: [read.count == 1 ? "You ship the Android release \(read[0]) [00:15]." : "Tom tests phone \(read[0]) [1]."])
            let requests = await summaryModel.kinds.count
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set(read.compactMap { meetings[$0]?.id }), question)
            let kinds = await summaryModel.kinds.dropFirst(requests)
            XCTAssertEqual(kinds.contains(.inEnglish), english != nil, question)
            XCTAssertTrue(kinds.contains(.answer), "a model writes the answer, not the English list of the app: \(question)")
            let input = await summaryModel.inputs.last ?? ""
            // The page of the one meeting of the time reads the question without its time.
            let asked = read.count == 1 ? "Question: \(try XCTUnwrap(withoutTime[question], question))\n" : question
            XCTAssertTrue(input.contains(asked), "the answer keeps the language of the question: \(input)")
        }

        // No meeting is from 3 January or from last Friday, 8 January.
        for (question, english) in [("¿Qué decidimos el 3 de enero?", "What did we decide on 3 January?"), ("Was haben wir letzten Freitag beschlossen?", "What did we decide last Friday?")] {
            await summaryModel.translate(to: english)
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let empty = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
            XCTAssertTrue(empty, question)
            guard case .noMeetingsFrom = coordinator.asks.libraryAnswer?.content else { return XCTFail(question) }
        }

        await summaryModel.translate(to: "Summarize December in two sentences")
        await summaryModel.nameWanted("summary")
        await summaryModel.answerQuestions(with: ["Tom tests phone 15 [1]."])
        let question = "Fasse den Dezember in zwei Sätzen zusammen"
        XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
        let summarized = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
        XCTAssertTrue(summarized)
        XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set([15, 20, 40].compactMap { meetings[$0]?.id }))
        let recap = await summaryModel.inputs.last ?? ""
        XCTAssertFalse(recap.contains("one list item for each meeting"), "the English text names the length: \(recap)")
    }

    func testAskYourMeetingsAboutTheDecisionsOfTodayReadsTheWholeLongMeetingOfToday() async throws {
        clock = Calendar.current.startOfDay(for: clock).addingTimeInterval(12 * 3_600)
        summaryModel = GatedSummaryModel(contextTokens: 16_384)
        _ = try await transcribedMeeting(daysAgo: 8, [(.them, "The office moves in March.")])
        let today = try await transcribedMeeting(Self.longTalk(500, saying: "We ship the Android release on Thursday.", at: 20))
        await summaryModel.answerQuestions(with: ["You ship the Android release on Thursday [05:00]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        let question = "What did we decide so far today?"
        XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

        XCTAssertTrue(answered)
        XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set([today.id]))
        let kinds = await summaryModel.kinds
        let input = await summaryModel.inputs.last ?? ""
        XCTAssertEqual(kinds, [.answer], "a question with no subject has no search words")
        XCTAssertEqual(Self.points(in: input).count, 499, "the model reads every line of the meeting")
    }

    func testAskYourMeetingsAboutAPersonReadsTheLinesOfAllMeetingsWhenTheirMeetingDoesNotAnswer() async throws {
        let me = MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true)
        _ = try await linkedMeeting(daysAgo: 1, [(.them, "The design review moves to Monday.")], attendees: [
            me, MeetingAttendee(name: "Priya Shah", email: "priya.shah@northwind.dev", isMe: false),
        ])
        let pricing = try await transcribedMeeting([(.them, "Priya sends the pricing page copy on Friday.")])
        await summaryModel.answerQuestions(with: ["This meeting does not say.", "This meeting does not say.", "Priya sends the pricing page copy on Friday [1 00:15]."])
        await summaryModel.nameTopic("Priya")
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When does Priya send the pricing page copy?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        let answerInputs = zip(kinds, inputs).filter { $0.0 == .answer }.map(\.1)
        XCTAssertTrue(answerInputs.first?.contains("<transcript>") == true, "the meeting with Priya is asked as its page asks it")
        XCTAssertTrue(answerInputs.last?.contains("[1 00:15] Others: Priya sends the pricing page copy on Friday.") == true, "then the found lines of all meetings")
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [pricing.id])
    }

    func testAskYourMeetingsReadsTheMeetingsThatHoldTheTopicOfTheQuestion() async throws {
        clock = Calendar.current.startOfDay(for: clock).addingTimeInterval(12 * 3_600)
        let me = MeetingAttendee(name: "Sam Rivera", email: "sam@example.com", isMe: true)
        let lease = try await transcribedMeeting(daysAgo: 60, [(.them, "The Tallinn lease starts in March."), (.them, "Priya signs the lease."), (.you, "Send me the lease.")])
        let freezer = try await transcribedMeeting(daysAgo: 40)
        let unreadable = store.folder(for: freezer.id).appendingPathComponent("segments.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: unreadable.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path) }
        let badge = try await linkedMeeting(daysAgo: 30, [(.them, "The badge on the job card is blue.")], attendees: [
            me, MeetingAttendee(name: "Priya Shah", email: "priya.shah@northwind.dev", isMe: false),
            MeetingAttendee(name: "Alex Wood", email: "alex.wood@northwind.dev", isMe: false),
        ])
        let parcel = try await linkedMeeting(daysAgo: 25, [(.them, "नहीं, मैं सीधे हब जाऊँगा."), (.you, "चाबी मेरे पास है.")], attendees: [
            me, MeetingAttendee(name: "Rohit Sharma", email: "rohit@fastparcels.example", isMe: false),
        ])
        let quotes = try await transcribedMeeting(daysAgo: 20, [(.them, "The van costs 900 dollars."), (.them, "The wood is still wet.")])
        let warehouse = try await transcribedMeeting(daysAgo: 16, [(.them, "गोदाम अगले हफ्ते बंद है."), (.them, "पैसा सोमवार को आएगा.")])
        let price = try await transcribedMeeting(daysAgo: 7, [(.them, "The van costs 800 dollars now.")])
        var summarized = [lease, freezer, badge, warehouse]
        for (meeting, overview) in zip(summarized, ["Priya signs the Tallinn lease.", "The freezer arrives on Monday.", "The badge stays blue.", "The warehouse is closed next week. Tom is overseeing the policies."]) {
            try await store.saveSummary("## Overview\n\(overview)", for: meeting.id)
        }
        for daysAgo in 1 ... 3 {
            let other = try await transcribedMeeting(daysAgo: daysAgo)
            try await store.saveSummary("## Overview\nThe team ships the Android release on Thursday.", for: other.id)
            summarized.append(other)
        }
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, topic, reply, read) in [
            ("When does the Tallinn lease start?", "Tallinn lease", "The Tallinn lease starts in March [00:15].", [lease.id]),
            ("Tallinn ki lease kab se hai?", "Tallinn lease", "The Tallinn lease starts in March [00:15].", [lease.id]),
            ("Is the warehouse open?", "Topic: warehouse", "गोदाम बंद है [00:15].", [warehouse.id]),
            ("Does the policy change?", "policy", "गोदाम बंद है [00:15].", [warehouse.id]),
            ("Does anyone oversee it?", "oversee", "गोदाम बंद है [00:15].", [warehouse.id]),
            ("पैसा कब आएगा?", "पैसा", "पैसा सोमवार को आएगा [00:30].", [warehouse.id]),
            ("What did Priya say about the lease?", "Priya, lease", "Priya signs the lease [00:30].", [lease.id]),
            ("why couldnt rohit take the parcel on his way back", "Rohit, parcel", "मैं सीधे हब जाऊँगा [00:15].", [parcel.id]),
            ("when can rohit bring the keys", "", "मैं सीधे हब जाऊँगा [00:15].", [parcel.id]),
            ("Did the wood dry?", "wood", "The wood is still wet [00:30].", [quotes.id]),
            ("Is the badge blue, and who signs the lease?", "badge, lease", "The badge is blue on the job card [1 00:15].", [badge.id, lease.id]),
            ("What does the van cost?", "Question: What does the van cost?\nTopic: van", "The van costs 800 dollars [1 00:15].", [price.id, quotes.id]),
            ("How much do the vans cost?", "vans", "The van costs 800 dollars [1 00:15].", [price.id, quotes.id]),
            ("Gaadi ka kiraya kitna hai?", "gaadi, van", "The van costs 800 dollars [1 00:15].", [price.id, quotes.id]),
            ("What did the van cost last week?", "van", "The van costs 800 dollars [00:15].", [price.id]),
            ("Is Android on time since the talk of last week?", "Android", "The team ships the Android release on Thursday [1].", Set(summarized.suffix(3).map(\.id))),
            ("When does the freezer arrive?", "freezer", "The freezer arrives on Monday [1].", [freezer.id]),
            ("Any blockers for the launch crew?", "None.", "The team ships the Android release on Thursday [1].", Set(summarized.dropFirst(2).map(\.id))),
            ("Which deadlines come first?", "meetings", "The team ships the Android release on Thursday [1].", Set(summarized.dropFirst(2).map(\.id))),
            ("What ships on Thursday?", "Thursday", "The team ships the Android release on Thursday [1].", Set(summarized.dropFirst(2).map(\.id))),
            ("any trouble for the crew", "any trouble for the crew: none", "The team ships the Android release on Thursday [1].", Set(summarized.dropFirst(2).map(\.id))),
            ("Does the launch crew wait?", "", "The team ships the Android release on Thursday [1].", Set(summarized.map(\.id))),
        ] as [(String, String, String, Set<UUID>)] {
            await summaryModel.nameTopic(topic)
            await summaryModel.answerQuestions(with: [reply])
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.read, read, question)
        }
    }

    func testAskYourMeetingsShowsWhatALaterMeetingChanged() async throws {
        let lease = try await transcribedMeeting(daysAgo: 60, [(.them, "The Tallinn lease starts in March."), (.them, "Priya signs it.")])
        let change = try await transcribedMeeting(daysAgo: 1, [(.them, "The lease starts in June now."), (.them, "Lunch is at one.")])
        _ = try await transcribedMeeting([(.them, "The lease is on the table."), (.them, "The party starts in August.")])
        await summaryModel.nameTopic("Tallinn lease")
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, replies, sentences, meetings) in [
            ("When does the Tallinn lease start?", [.success("It starts in March [00:15]."), .success("It starts in June now [1 00:15].")],
             ["It starts in March.", "Since then:", "It starts in June now."], [lease.id, nil, change.id]),
            ("From when is the Tallinn lease?", [.success("It starts in March [00:15]."), .success("It starts in June now.")],
             ["It starts in March.", "Since then:", "It starts in June now."], [lease.id, change.id, nil]),
            ("What is the start of the Tallinn lease?", [.success("It starts in March, not in June [00:15]."), .success("It starts in June [1 00:15].")],
             ["It starts in March, not in June.", "Since then:", "It starts in June."], [lease.id, nil, change.id]),
            ("Which month does the Tallinn lease start?", [.success("It starts in March [00:15]."), .success("Your meetings do not say.")],
             ["It starts in March."], [lease.id]),
            ("What is the first month of the Tallinn lease?", [.success("It starts in March [00:15]."), .success("It starts in March [1 00:15].")],
             ["It starts in March."], [lease.id]),
            ("In what month does the Tallinn lease start?", [.success("It starts in March [00:15]."), .failure(.failed(.timeout))],
             ["It starts in March."], [lease.id]),
            ("Who is signing the Tallinn lease?", [.success("Priya signs it [00:30].")],
             ["Priya signs it."], [lease.id]),
        ] as [(String, [Result<String, MeetingSummaryError>], [String], [UUID?])] {
            await summaryModel.answerQuestions(with: replies)
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
            XCTAssertEqual(text.sentences.map(\.text), sentences, question)
            XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, meetings, question)
            XCTAssertEqual(coordinator.asks.libraryAnswer?.read, Set(meetings.compactMap { $0 }), question)
        }
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, Array(repeating: [.topic, .answer, .answer], count: 6).flatMap { $0 } + [.topic, .answer], "a later meeting that shares only the lease gets no request")
    }

    func testAskYourMeetingsReadsTheLinesOfAllMeetingsWhenTheMeetingOfTheTopicDoesNotAnswer() async throws {
        let offsite = try await transcribedMeeting(daysAgo: 1, [(.them, "The offsite still has no budget.")])
        let teamDay = try await transcribedMeeting([(.them, "The team day in Lisbon is on Thursday.")])
        try await store.saveSummary("## Overview\nThe team plans a trip.", for: teamDay.id)
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, topic, notes, replies) in [
            ("When is the offsite?", "offsite", "", [.success("This meeting does not say."), .success("This meeting does not say.")]),
            ("Which day is the offsite?", "offsite", "", [.failure(.failed(.truncated))]),
            ("Which day is it?", "gondola", "", [.failure(.failed(.empty))]),
            ("What day is the offsite?", "offsite", String(repeating: "agenda ", count: 3_500), []),
        ] as [(String, String, String, [Result<String, MeetingSummaryError>])] {
            try await store.saveNotes(notes, for: offsite.id)
            await summaryModel.nameTopic(topic)
            await summaryModel.answerQuestions(with: replies + [.success("The offsite is on Thursday [1 00:15].")])
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
            XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [teamDay.id], question)
        }
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.topic, .answer, .answer, .searchWords, .answer] + [.topic, .answer, .searchWords, .answer] + [.topic, .searchWords, .answer, .answer] + [.topic, .searchWords, .answer])

        await summaryModel.failWords(with: .modelError)
        await summaryModel.answerQuestions(with: [.failure(.failed(.truncated))])
        XCTAssertTrue(coordinator.askLibrary(.question("Who feeds the sourdough?"), in: .all))
        let failed = await waitUntil { coordinator.asks.libraryFailure != nil }

        XCTAssertTrue(failed, "no line is found for a second request, so the page shows the cause and Try Again")
        XCTAssertEqual(coordinator.asks.libraryFailure?.error, .failed(.truncated))
    }

    func testAskYourMeetingsAsksOnceWhenASecondRequestWouldHoldTheSameLines() async throws {
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The office move is in March.")])
        _ = try await transcribedMeeting([(.them, "Priya plans the office move.")])
        await summaryModel.nameTopic("office move")
        await summaryModel.answerQuestions(with: ["Your meetings do not say."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who pays for the office move?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.topic, .answer, .searchWords])
    }

    func testAskYourMeetingsKeepsAFactOfTheMeetingsHeader() async throws {
        let release = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The budget review moves to January.")])
        let day = MeetingLibraryPrompt.day(release.startedAt, calendar: .current)
        await summaryModel.answerQuestions(with: ["The release sync was on \(day) [1 00:00]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When was the Android release sync?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["The release sync was on \(day)."], "the day stands in the header of meeting 1")
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [nil])
    }

    func testAskYourMeetingsShowsNoMarkThatHoldsNoTime() async throws {
        _ = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The budget review moves to January.")])
        await summaryModel.answerQuestions(with: ["Priya owns the pricing page copy for the launch [1 0100]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who owns the pricing page copy?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.plainText, "Priya owns the pricing page copy for the launch.")
    }

    func testAskYourMeetingsShowsTheSpeakerLabelsOfAnOlderSummaryAsPronouns() async throws {
        let release = try await transcribedMeeting()
        try await store.saveSummary("## Overview\nThem will send the pricing copy to You on Friday.", for: release.id)
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The budget review moves to January.")])
        await summaryModel.answerQuestions(with: ["Them to send the pricing copy to You on Friday [1]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        let answer = try await libraryAnswer("Who sends the pricing copy?", in: coordinator)

        XCTAssertEqual(answer.sentences.map(\.text), ["They will send the pricing copy to you on Friday."])
        XCTAssertEqual(answer.sentences.map(\.summaryOf), [release.id])
    }

    func testAskYourMeetingsReadsAnHourThatRepeatsTheMeetingNumberAsMinutes() async throws {
        let release = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The budget review moves to January.")])
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 1:00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.first?.cite?.meetingID, release.id)
        XCTAssertEqual(text.sentences.first?.cite?.seconds, 45, "meeting 1 has no line at 1:00:45")
    }

    func testAskYourMeetingsLinksALineInAnotherLanguageByItsTime() async throws {
        let hiring = try await transcribedMeeting([(.you, "QA hiring पर बात करनी थी."), (.them, "तीस दिसंबर, मंगलवार.")])
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The budget review moves to January.")])
        await summaryModel.answerQuestions(with: ["The interview is on Tuesday, December 30 [1 00:30]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When is the QA hiring interview?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [hiring.id], "the English sentence shares no word with its Hindi line")
        XCTAssertEqual(text.sentences.first?.cite?.seconds, 30)
    }

    func testAskYourMeetingsLinksASummaryInAnotherLanguageByItsMark() async throws {
        let launch = try await transcribedMeeting()
        try await store.saveSummary("## Action items\n- Rahul to update the pricing page by Wednesday.", for: launch.id)
        let hiring = try await transcribedMeeting(daysAgo: 1)
        try await store.saveSummary("## Action items\n- बजट मंजूर है।", for: hiring.id)
        _ = try await store.update(hiring.id) { $0.title = "Standup" }
        let pricing = try await transcribedMeeting(daysAgo: 2)
        try await store.saveSummary("## Decisions\n- Budget: $400.", for: pricing.id)
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, topic, reply, sentences, links) in [
            ("Welche Aufgaben sind noch offen?", "none", "Diese Aufgaben sind offen:\n- The office moves in March.\n- Die Preisseite wird bis Mittwoch aktualisiert [1].",
             ["Diese Aufgaben sind offen:", "Die Preisseite wird bis Mittwoch aktualisiert."], [nil, launch.id]),
            ("Welche Punkte sind noch offen?", "none", "- Budget:\n- Das Geld ist genehmigt.\n- Webseite:\n- Die Preisseite wird bis Mittwoch aktualisiert [1].",
             ["Webseite:", "Die Preisseite wird bis Mittwoch aktualisiert."], [nil, launch.id]),
            ("Wer macht die Preisseite fertig?", "Preisseite", "Rahul macht sie bis zum 20. Januar fertig [1].", ["Rahul macht sie bis zum 20. Januar fertig."], [launch.id]),
            ("Wann ist die Preisseite fertig?", "Preisseite", "- 20. Januar (Rahul) [1].", ["20. Januar (Rahul)."], [launch.id]),
            ("Is the money approved?", "money", "The budget was approved [2].", ["The budget was approved."], [hiring.id]),
            ("In which meeting was the money approved?", "money", "- Standup [2].", ["Standup."], [hiring.id]),
            ("Which of the tasks are still open?", "none", "राहुल पेज बदलेंगे [1].", ["राहुल पेज बदलेंगे."], [launch.id]),
            ("¿Qué tareas siguen abiertas?", "none", "Rahul updates the pricing page by Wednesday [1]. The office moves in March [1].", ["Rahul updates the pricing page by Wednesday."], [launch.id]),
            ("Anything new?", "none", "Decisions:\n- No agenda.\n- Rahul updates the pricing page by Wednesday [1].", ["Decisions:", "Rahul updates the pricing page by Wednesday."], [nil, launch.id]),
            ("Anything new?", "none", "The office moves in March [3].", [], []),
            ("What does the office cost?", "none", "किराया ₹900 है [2].", [], []),
            ("Anything new?", "none", "Marta lease sign करेंगी [2].", [], []),
            ("Anything new?", "none", "Your meetings do not say who pays [2]. Rahul updates the pricing page by Wednesday [1].", ["Rahul updates the pricing page by Wednesday."], [launch.id]),
            ("Budget?", "none", "$900 [1].", [], []),
            ("Who attended?", "none", "José de la Cruz [1].\nMaría del Carmen [1].\nPedro de los Santos [1].", [], []),
        ] as [(String, String, String, [String], [UUID?])] {
            await summaryModel.nameTopic(topic)
            await summaryModel.answerQuestions(with: [reply, "Your meetings do not say."])
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
            XCTAssertEqual(text.sentences.map(\.text), sentences, question)
            XCTAssertEqual(text.sentences.map { $0.summaryOf ?? $0.cite?.meetingID }, links, question)
        }
    }

    func testAskYourMeetingsShowsNoMeetingDayAsAFactOfASummaryInAnotherLanguage() async throws {
        clock = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        let hiring = try await transcribedMeeting()
        try await store.saveSummary("## Decisions\n- इंटरव्यू तीस जनवरी को होंगे।", for: hiring.id)
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The budget review moves to February.")])
        await summaryModel.nameTopic("QA interviews")
        await summaryModel.answerQuestions(with: ["The interviews are scheduled for:\n- Friday, January 15, 2027 [1].\n- The date is January 30th [1]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        let answer = try await libraryAnswer("When are the interviews for the QA role?", in: coordinator)

        XCTAssertEqual(answer.sentences.map(\.text), ["The interviews are scheduled for:", "The date is January 30th."])
        XCTAssertEqual(answer.sentences.map(\.summaryOf), [nil, hiring.id])
    }

    func testAskYourMeetingsKeepsAHeadingWhenASentenceUnderItStays() async throws {
        _ = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The budget review moves to January.")])
        await summaryModel.answerQuestions(with: [
            "Android release [1 00:45]:\n- We ship the Android release on Thursday [1 00:45].\nOwners:\n- Priya owns the pricing page copy for the launch [1 01:00].\nOpen points:\n- The office move is in March [1 01:30].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What did we decide about the launch?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [
            "Android release:",
            "We ship the Android release on Thursday.",
            "Owners:",
            "Priya owns the pricing page copy for the launch.",
        ], "a heading goes with its last sentence")
        XCTAssertEqual(text.sentences.map { $0.cite?.seconds }, [45, 45, nil, 60], "a heading keeps its own link")
    }

    func testAskYourMeetingsChecksTheItemsOfAListWithTheMarkOfALaterItem() async throws {
        let vendors = try await transcribedMeeting(daysAgo: 1, [(.them, "The vendor shortlist is Corvel, Ostra and Pinewood.")])
        _ = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["The shortlist:\n- Corvel\n- Ostra\n- Pinewood [1 00:15]"])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who is on the vendor shortlist?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["The shortlist:", "Corvel", "Ostra", "Pinewood"], "the model marked only the last item")
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [nil, vendors.id, vendors.id, vendors.id])
    }

    func testAskYourMeetingsLinksASummaryOnlyByALineAboutTheQuestion() async throws {
        let queue = try await transcribedMeeting(daysAgo: 1, [(.them, "Devraj owns the load test of the new queue.")])
        let audit = try await transcribedMeeting([(.you, "Morning everyone, thanks for joining.")])
        try await store.saveSummary("## Overview\nThe team planned the load test of the new queue.\n## Action items\n- Femi to ping the auditors about the SOC 2 letter.", for: audit.id)
        await summaryModel.answerQuestions(with: [
            "Femi owns the load test of the new queue [1].",
            "Devraj owns the load test of the new queue [1 00:15].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who owns the load test of the new queue?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["Devraj owns the load test of the new queue."], "the summary's line about Femi is not about the load test")
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [queue.id])
    }

    func testAskYourMeetingsLinksTheSummaryWhenTheMeetingHasNoLineAtTheTimeOfAMark() async throws {
        let clip = try await transcribedMeeting([(.them, "Marta approved the money for the clip.")])
        try await store.saveSummary("## Decisions\n- Video budget: 400 dollars, approved by Marta.\n## Action items\n- Femi to ping the auditors by 10 January.", for: clip.id)
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The office move is in March.")])
        await summaryModel.answerQuestions(with: [
            """
            The video budget:
            - $400 [1 10:33]
            - $900 [1 10:34]
            - $10 [1 10:34]
            - Marta approved 900 dollars for it [1 10:34]
            - 400 dollars for three clips with [1,000 views] in the spring season [1 10:35]
            - Marta approved it [1, Decisions]
            """,
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What is the video budget?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(
            text.sentences.map(\.text),
            [
                "The video budget:",
                "$400",
                "Marta approved 900 dollars for it",
                "400 dollars for three clips with [1,000 views] in the spring season",
                "Marta approved it",
            ],
            "no meeting holds $900, and the line with 10 is not about the budget"
        )
        XCTAssertEqual(text.sentences.map(\.summaryOf), [nil, clip.id, nil, nil, clip.id], "no line of the summary holds 900, or more than half of the words about the clips")

        try await store.saveSummary("## Decisions\n- Marta did not approve the video budget.", for: clip.id)
        await summaryModel.answerQuestions(with: ["Marta approved the video budget [1 10:33].", "Your meetings do not say."])
        XCTAssertTrue(coordinator.askLibrary(.question("Did Marta approve the video budget?"), in: .all))
        let denied = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("Did Marta approve the video budget?") }
        XCTAssertTrue(denied)
        guard case let .answer(denial) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(denial.sentences.map(\.text), [], "a sentence of the question's words needs the line at its time")
    }

    func testAskYourMeetingsKeepsNoSentenceThatOnlyALineOfASummaryAboutSomethingElseHolds() async throws {
        let audit = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        try await store.saveSummary("## Action items\n- Femi to ping the auditors about the SOC 2 letter.\n## Open questions\n- Nobody knows who signs off on the Tallinn lease.", for: audit.id)
        await summaryModel.answerQuestions(with: [
            "Femi pinged the auditors about the SOC 2 letter.",
            "Your meetings do not say.",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who signs off on the Tallinn lease?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [], "the summary line that holds the sentence is not about the lease")
    }

    func testAskYourMeetingsKeepsAFactInASentenceThatSaysWhatTheMeetingsDoNotSay() async throws {
        let vendor = try await transcribedMeeting(daysAgo: 1, [(.them, "The vendor contract ends on Friday, and legal signs it.")])
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        await summaryModel.answerQuestions(with: ["The notes do not say the hour, but the vendor contract ends on Friday [1 00:15]. Your meetings do not say when legal signs the vendor contract."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When does the vendor contract end?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [vendor.id], "only the phrase as a whole sentence is a refusal, and a sentence that starts with it needs a link")
    }

    func testAskYourMeetingsShowsNoHeadingThatSaysWhatTheMeetingsDoNotSay() async throws {
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The vendor contract ends on Friday, and legal signs it.")])
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        await summaryModel.answerQuestions(with: ["Your meetings do not say who owns these:\n- The vendor contract ends on Friday [1 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When does the vendor contract end?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["The vendor contract ends on Friday."], "a heading with no link that starts with the phrase goes, also when its item stays")
    }

    func testAskYourMeetingsKeepsNoFactBeforeATrailingNotSaid() async throws {
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The office lease is still open."), (.them, "The move is in March.")])
        _ = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["The move is in March [1 00:30]. Your meetings do not say."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who signs the office lease?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [], "a linked fact that shares no word with the question does not answer it")
    }

    func testAskYourMeetingsShowsTheTitleOfAMeetingThatTheReplyNamesByItsNumber() async throws {
        let office = try await transcribedMeeting(daysAgo: 1, [(.them, "The office move is in March.")])
        _ = try await store.update(office.id) { $0.title = "Office plan" }
        _ = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["Meeting 1: The office move is in March [1 00:15]. Next steps from Meeting 1 include the move in March [1 00:15]. The move in March came up in the meeting 1 day ago [1 00:15].\n- Meeting 1 (Office plan): The move is in March [1 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When is the office move?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [
            "Office plan: The office move is in March.",
            "Next steps from Office plan include the move in March.",
            "The move in March came up in the meeting 1 day ago.",
            "Office plan: The move is in March.",
        ], "the user does not see the numbers of the prompt, and each title one time")
    }

    func testAskYourMeetingsTakesACommonWordOfTheQuestionForNoName() async throws {
        let me = MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true)
        _ = try await linkedMeeting(daysAgo: 1, [(.them, "The office move is in March.")], attendees: [
            me, MeetingAttendee(name: "Bill Chen", email: "bill@northwind.dev", isMe: false),
        ])
        let hosting = try await transcribedMeeting([(.them, "We pay the hosting bill on Friday.")])
        await summaryModel.answerQuestions(with: ["You pay the hosting bill on Friday [1 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When do we pay the bill for the hosting?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        XCTAssertTrue(answer.read.contains(hosting.id), "\"bill\" after \"the\" is no name, so the scope keeps every meeting")
        guard case let .answer(text) = answer.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [hosting.id])
    }

    func testAskYourMeetingsLinksNoSentenceToALineByItsSpeakerAlone() async throws {
        let me = MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true)
        _ = try await linkedMeeting(daysAgo: 1, [(.them, "Let me check the contract."), (.you, "OK.")], attendees: [
            me, MeetingAttendee(name: "Priya Shah", email: "priya.shah@northwind.dev", isMe: false),
        ])
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        await summaryModel.answerQuestions(with: ["Priya will send the contract on Friday [1 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What are the next steps for the contract?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [], "the line \"Priya: Let me check the contract.\" says nothing about Friday")
    }

    func testAskYourMeetingsPutsNoMeetingFirstForADateWordInItsTitle() async throws {
        clock = Calendar.current.startOfDay(for: clock).addingTimeInterval(12 * 3_600)
        let review = try await transcribedMeeting(daysAgo: 3, [(.them, "Nothing to add.")])
        _ = try await store.update(review.id) { $0.title = "Today review" }
        try await store.saveSummary("## Overview\nThe vendor contract moved to Corvel.", for: review.id)
        let release = try await transcribedMeeting()
        try await store.saveSummary("## Overview\nThe vendor shortlist is final.", for: release.id)
        await summaryModel.answerQuestions(with: ["Your meetings do not say.", "Your meetings do not say."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What did we decide about the vendor today?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        let request = try XCTUnwrap(zip(kinds, inputs).first { $0.0 == .answer }?.1)
        let today = try XCTUnwrap(request.range(of: "The vendor shortlist is final.")).lowerBound
        let titled = try XCTUnwrap(request.range(of: "The vendor contract moved to Corvel.")).lowerBound
        XCTAssertLessThan(today, titled, "\"today\" names the time of the question, not the title \"Today review\"")
    }

    func testAskYourMeetingsKeepsARepeatedSentenceFromTheSummaryOfAnotherMeeting() async throws {
        let first = try await transcribedMeeting(daysAgo: 1, [(.them, "Nothing to add.")])
        try await store.saveSummary("## Decisions\n- The vendor shortlist is final.", for: first.id)
        let second = try await transcribedMeeting([(.them, "Nothing to add.")])
        try await store.saveSummary("## Decisions\n- The vendor shortlist is final.", for: second.id)
        await summaryModel.answerQuestions(with: ["The vendor shortlist is final [1]. The vendor shortlist is final [2]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Is the vendor shortlist final?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(Set(text.sentences.compactMap(\.summaryOf)), [first.id, second.id], "each meeting's summary keeps its link")
    }

    func testAskYourMeetingsReadsAMarkThatNamesTheMeetingAsItsHeaderDoes() async throws {
        let release = try await transcribedMeeting(daysAgo: 1, [(.them, "We ship the Android release on Thursday.")])
        _ = try await store.update(release.id) { $0.title = "Release plan" }
        try await store.saveSummary("## Decisions\n- The team set the Android release for Thursday.", for: release.id)
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        await summaryModel.answerQuestions(with: ["- The team set the Android release for Thursday [Meeting 1].\n- You ship the Android release on Thursday [Meeting 1 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When is the Android release?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["The team set the Android release for Thursday.", "You ship the Android release on Thursday."], "the mark shows neither as a bracket nor as the title")
        XCTAssertEqual(text.sentences.map(\.summaryOf), [release.id, nil])
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [nil, release.id])
    }

    func testAskYourMeetingsLinksTheSummaryThatASentenceNamesOrCites() async throws {
        let van = try await transcribedMeeting(daysAgo: 1, [(.them, "The vendor demo was short."), (.them, "The van costs 400 dollars a week.")])
        _ = try await store.update(van.id) { $0.title = "Van offer" }
        try await store.saveSummary("## Overview\nThe meeting compared two vans.\n## Decisions\n- The van costs 400 dollars a week.\n## Action items\n- Priya books the van.", for: van.id)
        let office = try await transcribedMeeting(daysAgo: 3, [(.them, "Nothing to add.")])
        _ = try await store.update(office.id) { $0.title = "Office plan" }
        try await store.saveSummary("## Action items\n- Dana calls the movers.\n- You order 2 desks.\n- The movers come on March ninth.", for: office.id)
        let coordinator = makeCoordinator()
        await coordinator.start()
        let vanDate = MeetingLibraryPrompt.day(van.startedAt, calendar: .current)
        let officeDate = MeetingLibraryPrompt.day(office.startedAt, calendar: .current)
        let vanDay = MeetingDayText.text(van.startedAt, now: clock)
        let officeDay = MeetingDayText.text(office.startedAt, now: clock)

        for (question, topic, reply, links, copied) in [
            ("What is unclear?", "none", "- Meeting 1: Van offer, \(vanDate). Priya books the van.\n- Dana calls the movers.",
             [van.id, van.id, nil], "- Van offer, \(vanDate). Priya books the van (Summary).\n- Dana calls the movers."),
            ("Who does what?", "none", "- Meeting 1 [1]: Van offer. Priya books the van and calls the driver.\n- Meeting 2 [2]: Dana calls the movers.",
             [van.id, van.id, office.id], "- Van offer. Priya books the van and calls the driver (\(vanDay) · Summary).\n- Office plan: Dana calls the movers (\(officeDay) · Summary)."),
            ("Is 500 dollars a week too much?", "none", "- The van costs 500 dollars a week.\n- Priya books the van [1].",
             [nil, van.id], "- The van costs 500 dollars a week.\n- Priya books the van (Van offer · \(vanDay) · Summary)."),
            ("What comes next?", "none", "Meeting 1 and Meeting 2 leave work open. Dana calls the movers.",
             [nil], "Dana calls the movers."),
            ("Who helps?", "none", "Meeting 1: Priya books the van. Dana calls the movers [2]. Priya calls the movers too.",
             [van.id, office.id, nil], "Van offer: Priya books the van (\(vanDay) · Summary). Dana calls the movers (Office plan · \(officeDay) · Summary). Priya calls the movers too."),
            ("Who goes where?", "none", "- Meeting 1: Priya books the van [1]. Dana books the office.\n- Meeting 2 [2]: You order 2 desks.",
             [van.id, nil, office.id], "- Van offer: Priya books the van (\(vanDay) · Summary). Dana books the office.\n- Office plan: You order 2 desks (\(officeDay) · Summary)."),
            ("Who does each task?", "none", "- The van costs 400 dollars a week [1].\n- Priya books the van [1].\n- The meeting compared two vans [1].\n- Dana calls the movers [2].\n- The van costs 500 dollars a week.\n- You order 2 desks [2].",
             [van.id, van.id, van.id, office.id, nil, office.id],
             "- The van costs 400 dollars a week (Van offer · \(vanDay) · Summary).\n- Priya books the van (Summary).\n- The meeting compared two vans (Summary).\n- Dana calls the movers (Office plan · \(officeDay) · Summary).\n- The van costs 500 dollars a week.\n- You order 2 desks (Office plan · \(officeDay) · Summary)."),
            ("Any updates?", "none", "- Meeting 2: You order 2 desks. Called.",
             [office.id], "- Office plan: You order 2 desks (\(officeDay) · Summary)."),
            ("Who drives?", "none", "- Meeting 1: Your meetings do not say.\n- Meeting 2 [2]: Dana calls the movers.",
             [office.id], "- Office plan: Dana calls the movers (\(officeDay) · Summary)."),
            ("What did they settle?", "none", "Priya books the van [1], but the price: Your meetings do not say.",
             [van.id], "Priya books the van, but the price: Your meetings do not say (Van offer · \(vanDay) · Summary)."),
            ("How much is it?", "none", "Van offers cost 400 dollars a week [1].",
             [van.id], "Van offers cost 400 dollars a week (Van offer · \(vanDay) · Summary)."),
            ("When is the move?", "none", "- Meeting 2 [2]: Dana calls the movers. They come on March 9.",
             [office.id, office.id], "- Office plan: Dana calls the movers. They come on March 9 (\(officeDay) · Summary)."),
            ("What went up?", "none", "The price of the Van offer went up between \(officeDate) and \(vanDate) [1].",
             [van.id], "The price of the Van offer went up between \(officeDate) and \(vanDate) (\(vanDay) · Summary)."),
            ("What is new?", "none", "- Meeting 2: Priya books the van.",
             [nil], "- Office plan: Priya books the van."),
            ("Any news?", "none", "- Meeting 2: The van costs 400 dollars.\n- Dana calls the movers [2 00:15].",
             [nil, office.id], "- Office plan: The van costs 400 dollars.\n- Dana calls the movers (Office plan · \(officeDay) · Summary)."),
            ("Who moves what?", "none", "- Dana drives the van for the movers.\n- You order 2 desks [2 00:47].",
             [nil, office.id], "- Dana drives the van for the movers.\n- You order 2 desks (Office plan · \(officeDay) · Summary)."),
            ("Who books what?", "none", "- Dana calls the movers of Office plan, and Priya the van of Van offer [2].",
             [office.id], "- Dana calls the movers of Office plan, and Priya the van of Van offer (Office plan · \(officeDay) · Summary)."),
            ("Could you write up the vendor demo?", "gondola", "The van costs 400 dollars a week [1]. The van demo was short [1].",
             [van.id, nil], "The van costs 400 dollars a week (Van offer · \(vanDay) · Summary). The van demo was short."),
            ("Where was the vendor demo?", "gondola", "The vendor demo took place in Meeting 1.",
             [nil], "The vendor demo took place in Van offer."),
        ] as [(String, String, String, [UUID?], String)] {
            await summaryModel.nameTopic(topic)
            await summaryModel.answerQuestions(with: [reply])
            XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
            let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }

            XCTAssertTrue(answered, question)
            let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
            guard case let .answer(text) = answer.content else { return XCTFail(question) }
            XCTAssertEqual(text.sentences.map(\.summaryOf), links, question)
            let linkText = coordinator.linkText(in: answer)
            XCTAssertEqual(text.text { "(\(linkText($0)))" }, copied, question)
        }
    }

    func testAskYourMeetingsKeepsACopiedHeaderAsTheAnswerOfWhenAPersonWasLastMet() async throws {
        let me = MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true)
        let dana = MeetingAttendee(name: "Dana Lee", email: "dana.lee@harbor.dev", isMe: false)
        let vendor = try await linkedMeeting(daysAgo: 1, [(.them, "The quotes came in this morning.")], attendees: [me, dana])
        _ = try await store.update(vendor.id) { $0.title = "Vendor sync" }
        try await store.saveSummary("## Overview\nThe team compared the vendor quotes.", for: vendor.id)
        let phones = try await linkedMeeting(daysAgo: 8, [(.them, "The two phones come on Friday.")], attendees: [me, dana])
        _ = try await store.update(phones.id) { $0.title = "Test phones" }
        try await store.saveSummary("## Overview\nThe team ordered two phones.", for: phones.id)
        let vendorDay = MeetingLibraryPrompt.day(vendor.startedAt, calendar: .current)
        let phonesDay = MeetingLibraryPrompt.day(phones.startedAt, calendar: .current)
        await summaryModel.answerQuestions(with: [
            "You last talked to Dana in two meetings:\n* Meeting 1: Vendor sync, \(vendorDay). With Dana Lee. [1]\n* Meeting 2 (Test phones, \(phonesDay)) [2]\n* Dana approved a discount [1].\nThe Vendor sync was on \(vendorDay) [1].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When did I last talk to Dana?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [
            "You last talked to Dana in two meetings:",
            "Vendor sync, \(vendorDay).",
            "With Dana Lee.",
            "Test phones (\(phonesDay))",
            "The Vendor sync was on \(vendorDay).",
        ], "a copied header shows its title once")
        XCTAssertEqual(text.sentences.map(\.summaryOf), [nil, vendor.id, vendor.id, phones.id, vendor.id], "a copied header is the source of its own facts, but of no other fact")

        await summaryModel.answerQuestions(with: ["Dana Lee [1]."])
        XCTAssertTrue(coordinator.askLibrary(.question("Who owns the vendor contract?"), in: .all))
        let owner = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("Who owns the vendor contract?") }
        XCTAssertTrue(owner)
        guard case let .answer(other) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(other.sentences.compactMap(\.summaryOf), [], "the header is no source of an answer to a question about another fact")

        await summaryModel.answerQuestions(with: ["The Vendor sync was not on \(vendorDay) [1]. The Vendor sync on \(vendorDay) was without Dana Lee [1]. The Vendor sync was before \(vendorDay) [1]."])
        XCTAssertTrue(coordinator.askLibrary(.question("When did I last see Dana?"), in: .all))
        let denied = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("When did I last see Dana?") }
        XCTAssertTrue(denied)
        guard case let .answer(denial) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(denial.sentences.compactMap(\.summaryOf), [], "a copy of the header that denies or moves it has no source")

        await summaryModel.answerQuestions(with: ["Dana Lee [1]."])
        XCTAssertTrue(coordinator.askLibrary(.question("Who attended the Vendor sync?"), in: .all))
        let attended = await waitUntil { coordinator.asks.libraryAnswer?.request == .question("Who attended the Vendor sync?") }
        XCTAssertTrue(attended)
        guard case let .answer(attendees) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(attendees.sentences.map(\.summaryOf), [vendor.id], "the header answers who attended the meeting")
    }

    func testAskYourMeetingsAboutWorkOfThisWeekReadsAMeetingOfLastWeek() async throws {
        clock = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: clock)).start.addingTimeInterval(3.5 * 86_400)
        let lastWeek = try await transcribedMeeting(daysAgo: 7, [(.them, "You have to send the deck to legal next week.")])
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        let earlier = try await transcribedMeeting(daysAgo: 10, [(.them, "You have to send the invoice by Friday.")])
        try await store.saveSummary("## Action items\n- [ ] You will send the deck to legal next week.", for: lastWeek.id)
        try await store.saveSummary("## Action items\n- [ ] I will send the invoice by Friday.\n- [ ] Book the room by Friday.", for: earlier.id)
        let coordinator = makeCoordinator()
        await coordinator.start()

        let (ask, list) = try await openWork("What do I have to do this week?", in: coordinator)

        XCTAssertEqual(list.rows.map(\.row.meetingID), [lastWeek.id], "\"this week\" can say when the work is due, not when the meeting was")
        XCTAssertEqual(MeetingOpenWorkText.lines(ask.work, list: list, shownRows: 20), [
            "From the summaries of 2 meetings.",
            "No summary was read for 1 meeting.",
            "1 open item gives a due day before today.",
            "1 open item does not say who does it. It can be yours.",
        ], "work that is late still has to be done, also when the item names no one")
    }

    func testAskYourMeetingsTakesAQuestionWordAsANameOnlyWhenItCanBeOne() async throws {
        _ = try await linkedMeeting([(.you, "The Android release notes need new screenshots.")], attendees: [
            MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true),
            MeetingAttendee(name: "Will Turner", email: "will@northwind.dev", isMe: false),
        ])
        let release = try await transcribedMeeting(daysAgo: 1, [(.them, "Priya will ship the Android release on Thursday.")])
        let withAnneMarie = try await linkedMeeting(daysAgo: 2, [(.them, "Anne-Marie wants the Android release on Friday.")], attendees: [
            MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true),
            MeetingAttendee(name: "Anne-Marie Roth", email: "anne-marie@northwind.dev", isMe: false),
        ])
        await summaryModel.answerQuestions(with: ["Priya will ship the Android release on Thursday [2 00:15]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("Who will ship the Android release?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        let answerInputs = zip(kinds, inputs).filter { $0.0 == .answer }.map(\.1)
        XCTAssertEqual(answerInputs.count, 1)
        XCTAssertTrue(answerInputs.first?.contains("Priya will ship the Android release on Thursday.") == true, "\"will\" is no name of Will Turner, so the meeting without him is read too")
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [release.id])

        await summaryModel.answerQuestions(with: ["Anne-Marie wants the Android release on Friday [1 00:15]."])
        XCTAssertTrue(coordinator.askLibrary(.question("What did Anne-Marie say about the Android release?"), in: .all))
        let named = await waitUntil { coordinator.asks.libraryAnswer?.read == [withAnneMarie.id] }
        XCTAssertTrue(named, "a hyphenated first name keeps only the meetings with that person")
    }

    func testAskYourMeetingsDropsASentenceWithNoLinkThatIsNotAboutTheQuestion() async throws {
        _ = try await transcribedMeeting([(.them, "We decided to drop Halcyon and go with Brightwell for the payment gateway.")])
        _ = try await transcribedMeeting(daysAgo: 1, [(.you, "For the logo redesign we go with the blue mark from Studio Nine.")])
        await summaryModel.answerQuestions(with: ["We go with the blue mark from Studio Nine. Drop Halcyon and go with Brightwell."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What did we decide about the logo redesign?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), ["We go with the blue mark from Studio Nine."], "a line about the question supports the first sentence; the second has only a line about the payment gateway")
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [nil])
    }

    func testAskYourMeetingsAboutAPersonReadsTheirMeetingsAndLinksOnlyTheirLines() async throws {
        let me = MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true)
        _ = try await linkedMeeting(attendees: [
            me, MeetingAttendee(name: "Dana Kowalski", email: "dana@northwind.dev", isMe: false),
            MeetingAttendee(name: "Marcus Hale", email: "marcus@northwind.dev", isMe: false),
        ])
        let withPriya = try await linkedMeeting(daysAgo: 1, releaseLines + [(.them, "Arjun proposed moving the design review to Tuesday.")], attendees: [
            me, MeetingAttendee(name: "Priya Shah", email: "priya.shah@northwind.dev", isMe: false),
            MeetingAttendee(name: "Arjun Rao", email: "arjun@northwind.dev", isMe: false),
        ])
        _ = try await linkedMeeting(daysAgo: 3, [(.them, "The office move is in March.")], attendees: [
            me, MeetingAttendee(name: "Priya Shah", email: "priya.shah@northwind.dev", isMe: false),
        ])
        await summaryModel.answerQuestions(with: [
            "Priya owns the pricing page copy for the launch [1 01:00]. Priya said the design review moved to Monday afternoon [1 00:30]. Priya proposed moving the design review to Tuesday [1 01:45].",
        ])
        await summaryModel.nameTopic("Priya")
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("What did Priya's team say about the launch?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        XCTAssertEqual(answer.read, [withPriya.id], "a question that names a person reads only the meetings with that person")
        guard case let .answer(text) = answer.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.map(\.text), [
            "Priya owns the pricing page copy for the launch.",
            "Priya said the design review moved to Monday afternoon.",
            "Priya proposed moving the design review to Tuesday.",
        ])
        XCTAssertEqual(text.sentences.map { $0.cite?.meetingID }, [withPriya.id, nil, nil], "a line of Others that does not name Priya, also one that names Arjun, is no source of what Priya said")
        let inputs = await summaryModel.inputs
        let input = try XCTUnwrap(inputs.last)
        XCTAssertTrue(input.contains("With Priya Shah, Arjun Rao."), "an on-device model gets the attendees")
        XCTAssertTrue(input.contains("[1 00:30] Others: The design review moved to Monday afternoon this week."))
    }

    func testAskYourMeetingsWithNoFinishedMeetingAsksNoModel() async throws {
        let interrupted = try await transcribedMeeting(status: .interrupted)
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: interrupted.id)
        XCTAssertTrue(coordinator.asks.ask(.question("Who owns the budget?"), about: interrupted, segments: segments, notes: ""))
        _ = await waitUntil { await self.summaryModel.waiting }
        let meetingAsk = await summaryModel.kinds

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        let stopped = await waitUntil { await !self.summaryModel.waiting }
        await summaryModel.open()

        guard case .noMeetings = coordinator.asks.libraryAnswer?.content else { return XCTFail("\"No meetings to ask yet.\"") }
        XCTAssertTrue(stopped, "one Ask at a time: the meeting Ask stops")
        XCTAssertNil(coordinator.asks.working)
        XCTAssertNil(coordinator.asks.answers[interrupted.id])
        XCTAssertEqual(coordinator.asks.takeQuestionBack(interrupted.id), "Who owns the budget?")
        let kinds = await summaryModel.kinds
        XCTAssertFalse(meetingAsk.isEmpty)
        XCTAssertEqual(kinds, meetingAsk, "Ask your meetings ran no model")
    }

    func testAMeetingThatChangesBeforeAskYourMeetingsReadsItStopsTheAsk() async throws {
        let release = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 3, [(.them, "The office move is in March.")])
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:45]."])
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        _ = await waitUntil { await self.summaryModel.waiting }
        let segments = try await coordinator.transcript(of: release.id)
        try await coordinator.editTranscript(release.id, texts: [segments[2].id: "We ship the Android release on Friday."], deleteEmpty: true)
        await summaryModel.open()
        let ended = await waitUntil { coordinator.asks.libraryWorking == nil }

        XCTAssertTrue(ended)
        XCTAssertNil(coordinator.asks.libraryAnswer)
        XCTAssertEqual(coordinator.asks.libraryDraft(in: .all), "When do we ship the Android release?", "the field gets the question back")
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.topic, .searchWords], "no model reads the lines of a meeting that changed")
    }

    func testAnAskInPlaceOfAnotherGivesItsQuestionBack() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: meeting.id)

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        XCTAssertTrue(coordinator.asks.ask(.question("Who owns the budget?"), about: meeting, segments: segments, notes: ""))
        let libraryBack = coordinator.asks.libraryDraft(in: .all)
        coordinator.asks.setLibraryDraft("What did we decide about pricing?", in: .all)
        XCTAssertTrue(coordinator.askLibrary(.question("What did we decide about pricing?"), in: .all))
        coordinator.asks.setLibraryDraft("", in: .all)
        coordinator.asks.setLibraryDraft("Who decided", in: .all)
        let meetingBack = coordinator.asks.takeQuestionBack(meeting.id)
        XCTAssertTrue(coordinator.asks.ask(.question("Who owns the launch?"), about: meeting, segments: segments, notes: ""))
        XCTAssertTrue(coordinator.asks.ask(.question("When is the launch?"), about: meeting, segments: segments, notes: ""))
        await summaryModel.open()

        XCTAssertEqual(libraryBack, "When do we ship the Android release?", "the empty Meetings page field gets its question back")
        XCTAssertEqual(meetingBack, "Who owns the budget?", "the meeting's field gets its question back, also with its page closed")
        XCTAssertEqual(coordinator.asks.libraryDraft(in: .all), "Who decided", "a field with text keeps it")
        coordinator.asks.setLibraryDraft("", in: .all)
        XCTAssertEqual(coordinator.asks.libraryDraft(in: .all), "What did we decide about pricing?", "the field takes the question once it is empty")
        XCTAssertNil(coordinator.asks.takeQuestionBack(meeting.id), "a new Ask of the same meeting takes the place of its question")
    }

    func testAMeetingThatChangesWhileAskYourMeetingsReadsItStopsTheAsk() async throws {
        let release = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:45]."])
        await summaryModel.hold(.answer)
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        _ = await waitUntil { await self.summaryModel.kinds.count == 2 }
        let segments = try await coordinator.transcript(of: release.id)
        try await coordinator.editTranscript(release.id, texts: [segments[2].id: "We ship the Android release on Friday."], deleteEmpty: true)

        XCTAssertNil(coordinator.asks.libraryWorking, "the Ask stops at the change")
        let stopped = await waitUntil { await !self.summaryModel.waiting }
        XCTAssertTrue(stopped, "the model request ends with the Ask")
        await summaryModel.open()
        XCTAssertNil(coordinator.asks.libraryAnswer)
    }

    func testAMeetingThatJoinsTheScopeOfAnAnswerEndsItAndGivesTheQuestionBack() async throws {
        _ = try await transcribedMeeting()
        let budget = try await transcribedMeeting([(.you, "The budget review moves to the second week of January.")])
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()
        try await coordinator.moveToTrash(budget.id)

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }
        try await coordinator.restore(budget.id)

        XCTAssertTrue(answered)
        XCTAssertNil(coordinator.asks.libraryAnswer, "the answer did not ask the restored meeting")
        XCTAssertEqual(coordinator.asks.libraryDraft(in: .all), "When do we ship the Android release?", "the field gets the question back")
    }

    func testASearchOfTheListFindsTitlesAndTheFirstLineInEachSpelling() async throws {
        let titled = try await transcribedMeeting(daysAgo: 1, [(.them, "Nothing to add.")])
        let guide = "ガイドを送ります。".decomposedStringWithCanonicalMapping
        let persian = "من می\u{200C}خواهم بیایم."
        let spoken = try await transcribedMeeting([
            (.you, "The café budget is fine."),
            (.them, "मैं कल तक फ़ाइनल कर दूँगा."),
            (.them, guide),
            (.them, persian)
        ])
        try await store.saveNotes("Ask about the BUDGET.", for: spoken.id)
        let coordinator = makeCoordinator()
        await coordinator.start()
        try await coordinator.rename(titled.id, to: "Budget round")

        let budget = await coordinator.search(coordinator.meetings, for: "budget")
        let cafe = await coordinator.search(coordinator.meetings, for: "Cafe")
        let hindi = await coordinator.search(coordinator.meetings, for: "फाइनल कर दूंगा")
        let japanese = await coordinator.search(coordinator.meetings, for: "ガイド")
        let withoutJoiner = await coordinator.search(coordinator.meetings, for: "میخواهم")
        let none = await coordinator.search(coordinator.meetings, for: "zebra")

        XCTAssertEqual(budget, MeetingListMatches(ids: [titled.id, spoken.id], lines: [spoken.id: "Ask about the BUDGET."]))
        XCTAssertEqual(cafe, MeetingListMatches(ids: [spoken.id], lines: [spoken.id: "The café budget is fine."]))
        XCTAssertEqual(hindi, MeetingListMatches(ids: [spoken.id], lines: [spoken.id: "मैं कल तक फ़ाइनल कर दूँगा."]))
        XCTAssertEqual(japanese, MeetingListMatches(ids: [spoken.id], lines: [spoken.id: guide]))
        XCTAssertEqual(withoutJoiner, MeetingListMatches(ids: [spoken.id], lines: [spoken.id: persian]))
        XCTAssertEqual(none, MeetingListMatches())
    }

    func testAFolderHoldsItsMeetingsAndAddsTheNextMeetingOfItsSeries() async throws {
        let synced = try await transcribedMeeting(daysAgo: 7, [(.you, "We ship the Android release on Thursday.")])
        _ = try await store.update(synced.id) {
            $0.link(to: self.calendarEvent("Weekly product sync", in: -7 * 86_400 - 3_600, seriesID: "sync"))
        }
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "We ship the Android release on Thursday at the Monday standup.")])
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, seriesID: "sync")
        calendar.access = .granted
        calendar.events = [sync]
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:15]."])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()

        let product = try await coordinator.createFolder(named: " Product ", adding: synced.id)
        var sameName: Error?
        do {
            try await coordinator.createFolder(named: "product")
        } catch {
            sameName = error
        }
        let asked = coordinator.seriesQuestion(in: product)?.seriesID
        try await coordinator.decideFutureMeetings(of: "sync", in: product, adds: true)
        let askedAfter = coordinator.seriesQuestion(in: product)
        await coordinator.startRecording(for: sync, joins: false)
        let recording = try XCTUnwrap(coordinator.live?.id)
        let inFolder = coordinator.folder(product)?.meetingIDs
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        try await store.saveNotes("Ship on Thursday.", for: recording)
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(recording)?.status == .done }
        let folderAdds = analytics.trackedEvents.filter { $0.name == "meeting_folder_added" }.map { $0.props["auto"] }

        coordinator.listScope = .folder(product)
        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release at the Monday standup?"), in: .folder(product)))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }
        let inputs = await summaryModel.inputs
        let answerMeetings = coordinator.asks.libraryAnswer?.meetings
        await summaryModel.hold(.answer)
        XCTAssertTrue(coordinator.askLibrary(.question("What did we decide about the release?"), in: .folder(product)))
        let held = await waitUntil { await self.summaryModel.waiting }
        try await coordinator.deleteFolder(product)
        let stopped = await waitUntil { await !self.summaryModel.waiting }
        await summaryModel.open()
        let saved = await MeetingFolderStore(meetings: store).folders().folders

        XCTAssertEqual(sameName as? MeetingFolderError, .nameTaken, "two folders cannot share a name, case ignored")
        XCTAssertEqual(asked, "sync", "the folder asks about the series of its meeting")
        XCTAssertNil(askedAfter, "an answered series does not ask again")
        XCTAssertEqual(inFolder, [synced.id, recording], "a new recording of the series joins the folder")
        XCTAssertEqual(folderAdds, [.bool(false), .bool(true)], "one event for the user's add, one for the series add")
        XCTAssertTrue(finished)
        XCTAssertTrue(answered)
        XCTAssertEqual(answerMeetings, [synced.id, recording], "the Ask reads only the meetings of the folder")
        XCTAssertTrue(inputs.contains { $0.contains("We ship the Android release on Thursday.") })
        XCTAssertFalse(inputs.contains { $0.contains("on Thursday at the Monday standup.") }, "the best line is in a meeting outside the folder")
        XCTAssertEqual(event("meeting_asked")?["scope"], .label("folder"))
        XCTAssertTrue(held)
        XCTAssertTrue(stopped, "Delete Folder stops the folder's Ask at the model")
        XCTAssertEqual(coordinator.listScope, .all, "a deleted folder's list shows all meetings")
        XCTAssertNil(coordinator.asks.libraryAnswer, "the folder's answer goes with it")
        XCTAssertNil(coordinator.asks.libraryWorking)
        XCTAssertEqual(saved, [], "the delete is saved")
        XCTAssertEqual(coordinator.meetings.count, 3, "the meetings stay")
    }

    func testPeopleComeFromAttendeesAndAPersonPageAsksOnlyTheirMeetings() async throws {
        let me = MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true)
        let older = try await linkedMeeting(daysAgo: 2, [(.you, "We ship the Android release on Thursday.")], attendees: [
            me, MeetingAttendee(name: "Priya", email: "priya.shah@northwind.dev", isMe: false),
        ])
        // The user's second address is marked only on a declined event of
        // the calendar.
        _ = try await linkedMeeting(daysAgo: 1, [(.them, "We ship the Android release on Thursday at the Monday standup.")], attendees: [
            MeetingAttendee(name: "Kishan", email: "kishan@studio.dev", isMe: false),
            MeetingAttendee(name: "Lena Ortiz", email: "lena@gmail.com", isMe: false),
        ])
        let offsite = calendarEvent("Offsite", in: 3600)
        calendar.access = .granted
        calendar.events = [MeetingEvent(
            id: offsite.id, seriesID: nil, calendarID: offsite.calendarID, title: offsite.title, end: offsite.end,
            isAllDay: false, isDeclined: true,
            attendees: [MeetingAttendee(name: "Kishan", email: "kishan@studio.dev", isMe: true)],
            location: nil, callLink: nil
        )]
        // The user's address on a calendar that does not mark the user.
        let newer = try await linkedMeeting([(.them, "We ship the Android release on Thursday, not Friday.")], attendees: [
            MeetingAttendee(name: "Kishan", email: "Kishan@Example.com", isMe: false),
            MeetingAttendee(name: "Priya Shah", email: "Priya.Shah@Northwind.dev", isMe: false),
            MeetingAttendee(name: "Arjun Rao", email: "arjun@acme.co.uk", isMe: false),
        ])
        await summaryModel.fail(with: .notReady)
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:15]."])
        let coordinator = makeCoordinator()
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let learned = await waitUntil { coordinator.people.people.count == 3 }
        let people = coordinator.people.people
        let priya = try XCTUnwrap(people.first)

        coordinator.listScope = .person(priya.key)
        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release at the Monday standup?"), in: .person(priya.key)))
        let failed = await waitUntil { coordinator.asks.libraryFailure != nil }
        await summaryModel.succeed()
        await coordinator.tryAgainLibrary()
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }
        let inputs = await summaryModel.inputs
        let email = MeetingFollowUpEmailEditor(meetings: coordinator, record: try XCTUnwrap(coordinator.record(newer.id)), body: "")

        XCTAssertTrue(learned)
        XCTAssertEqual(people.map(\.name), ["Priya Shah", "Arjun Rao", "Lena Ortiz"], "the user is no person, also where a calendar does not mark the user")
        XCTAssertEqual(priya.meetingIDs, [newer.id, older.id], "one address in two cases is one person, with the name of the newest meeting")
        XCTAssertEqual(people.map { $0.company?.name }, ["Northwind", "Acme", nil], "a gmail address has no company")
        XCTAssertEqual(coordinator.people.companies.map(\.domain), ["northwind.dev", "acme.co.uk"])
        XCTAssertNotNil(event("meeting_person_opened"))
        XCTAssertTrue(failed)
        XCTAssertTrue(answered)
        XCTAssertEqual(coordinator.asks.libraryAnswer?.meetings, [older.id, newer.id], "Try Again asks the meetings of the person")
        XCTAssertTrue(inputs.last?.contains("We ship the Android release on Thursday") == true)
        XCTAssertFalse(inputs.last?.contains("on Thursday at the Monday standup") == true, "the best line is in a meeting without the person")
        XCTAssertEqual(event("meeting_asked")?["scope"], .label("person"))
        XCTAssertEqual(email.recipients.map(\.address), ["Priya.Shah@Northwind.dev", "arjun@acme.co.uk"], "the user gets no chip")
    }

    func testAFirstLaunchWithNoMeetingOpensTheSearchIndexWithNoError() async throws {
        let log = AppLogger.shared.logFileURL
        AppLogger.shared.flush()
        let before = try Data(contentsOf: log).count
        let coordinator = makeCoordinator()

        await coordinator.start()
        await coordinator.index.wait(through: 1)
        AppLogger.shared.flush()
        let logged = try String(decoding: Data(contentsOf: log).dropFirst(before), as: UTF8.self)

        XCTAssertTrue(FileManager.default.fileExists(atPath: indexFile.path), "the index opened")
        XCTAssertFalse(logged.contains("meeting index"), logged)
    }

    func testAskYourMeetingsAfterALaunchCitesTheTranscriptOnDisk() async throws {
        let release = try await transcribedMeeting()
        let first = makeCoordinator()
        await first.start()
        await first.index.wait(through: 1)
        let renewed = try await store.savedSegments(of: release.id).map {
            MeetingSegment(id: UUID(), track: $0.track, audioStart: $0.audioStart, audioEnd: $0.audioEnd, text: $0.text)
        }
        try await store.replaceSegments(renewed, of: release.id)
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(text) = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.first?.cite?.line, renewed[2].id, "the launch check put the new lines in the index")
    }

    func testAnAskWhileRecordingGoesOnThroughTheStopAndItsTimesOpenTheFinalLines() async throws {
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: "Them speaks here."])
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:00]."])
        await summaryModel.hold(.answer)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        record(you: tone(2.5, level: 0.3) + silence(4), them: silence(6.5))
        let shown = await waitUntil { session.transcript.lines.count == 1 }

        XCTAssertTrue(coordinator.askLive(.question("When do we ship the Android release?"), notes: ""))
        let asking = await waitUntil { await self.summaryModel.kinds.contains(.answer) }
        record(you: silence(6.5), them: tone(2.5, level: 0.5) + silence(4))
        await coordinator.stop()
        let workingAfterStop = coordinator.asks.working?.meetingID == session.id
        let finished = await waitUntil { coordinator.record(session.id)?.status.hasFinalTranscript == true }
        await summaryModel.open()
        let answered = await waitUntil { coordinator.asks.answers[session.id] != nil }
        let final = try await coordinator.transcript(of: session.id)
        let saved = try XCTUnwrap(coordinator.asks.answers[session.id])

        XCTAssertTrue(shown)
        XCTAssertTrue(asking)
        XCTAssertTrue(workingAfterStop, "the stop does not stop the Ask")
        XCTAssertTrue(finished)
        XCTAssertTrue(answered)
        XCTAssertEqual(final.map(\.text), ["We ship the Android release on Thursday.", "Them speaks here."])
        XCTAssertEqual(saved.answer.sentences.first?.cite?.segment(in: final)?.text, "We ship the Android release on Thursday.", "the time opens the line of the final transcript")
        XCTAssertEqual(
            saved.changes(notes: "", segments: final, speakerLabels: coordinator.record(session.id)?.speakerLabels),
            [],
            "a line after the Ask is no change of what it read"
        )
    }

    func testDuringTheCountdownAfterTheCallEndedAnAskReadsNoLineAfterTheCallsEnd() async throws {
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:00]."])
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: "I fix the build after the call."])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let session = try XCTUnwrap(coordinator.live)

        // Words from 0 to 2.5 s; the call ends at 6.5 s; more words from 6.8 s.
        record(you: tone(2.5, level: 0.3) + silence(4), them: silence(6.5))
        hold([], after: 6.5)
        let card = coordinator.callCard
        record(you: silence(0.3) + tone(2.5, level: 0.5) + silence(6), them: silence(8.8))
        let shown = await waitUntil { session.transcript.lines.count == 2 }

        XCTAssertTrue(coordinator.askLive(.question("When do we ship the Android release?"), notes: ""))
        let answered = await waitUntil { coordinator.asks.answers[session.id] != nil }
        let inputs = await summaryModel.inputs
        let request = try XCTUnwrap(inputs.last)

        if case let .callEnded(_, _, _, stopsAt) = card {
            XCTAssertNotNil(stopsAt, "the countdown runs")
        } else {
            XCTFail("the call-ended card shows")
        }
        XCTAssertTrue(shown, "the live transcript shows the line after the call's end")
        XCTAssertTrue(answered)
        XCTAssertTrue(request.contains("We ship the Android release on Thursday."))
        XCTAssertFalse(request.contains("fix the build"), "the stop cuts the line after the call's end, so the Ask does not read it")
    }

    func testAnAnswerThatReadSpeechAfterASilentCallEndedGoesAtTheStop() async throws {
        await summaryModel.answerQuestions(with: ["- We ship the Android release on Thursday [00:00]."])
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: "My bank code is in the top drawer."])
        let coordinator = makeCoordinator()
        let session = try await recordPastASilentCallEnd(coordinator)

        XCTAssertTrue(coordinator.askLive(.question("When do we ship the Android release?"), notes: ""))
        let answered = await waitUntil { coordinator.asks.answers[session.id] != nil }
        let answer = coordinator.asks.answers[session.id]
        let counting = await endSilentCall(coordinator)
        await coordinator.stopEndedCall()

        XCTAssertTrue(answered)
        XCTAssertEqual(answer?.answer.sentences.count, 1)
        XCTAssertTrue(counting)
        XCTAssertNil(coordinator.asks.answers[session.id], "the answer read speech that the stop cut at the call's last sound")
    }

    func testAnAskThatReadSpeechAfterASilentCallEndedStopsAtTheStop() async throws {
        await summaryModel.answerQuestions(with: ["- We ship the Android release on Thursday [00:00]."])
        await summaryModel.hold(.answer)
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: "My bank code is in the top drawer."])
        let coordinator = makeCoordinator()
        let session = try await recordPastASilentCallEnd(coordinator)

        XCTAssertTrue(coordinator.askLive(.question("When do we ship the Android release?"), notes: ""))
        let asking = await waitUntil { await self.summaryModel.waiting }
        let counting = await endSilentCall(coordinator)
        await coordinator.stopEndedCall()
        let stopped = coordinator.asks.working == nil
        await summaryModel.open()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(asking)
        XCTAssertTrue(counting)
        XCTAssertTrue(stopped)
        XCTAssertNil(coordinator.asks.answers[session.id], "no answer from speech that the stop cut")
    }

    func testTheStopAtACallEndKeepsLinesThatItCannotRead() async throws {
        let coordinator = makeCoordinator()
        let session = try await recordPastASilentCallEnd(coordinator)
        let counting = await endSilentCall(coordinator)
        let file = store.folder(for: session.id).appendingPathComponent("segments.jsonl")
        let before = try Data(contentsOf: file)

        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        await coordinator.stopEndedCall()
        let finished = await waitUntil { coordinator.record(session.id)?.status == .interrupted }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        XCTAssertTrue(counting)
        XCTAssertTrue(finished)
        XCTAssertEqual(coordinator.record(session.id)?.transcriptFailure, "Suniye can’t read the transcript.")
        XCTAssertEqual(try Data(contentsOf: file), before, "the stop does not write the lines that it could not read")
    }

    func testAnAskThatTheModelRefusesSaysTheMeetingDoesNotSay() async throws {
        let meeting = try await transcribedMeeting()
        let refusals = [
            "This meeting does not say.",
            "This meeting does not say. [00:45]",
            "- **the meeting does not say**",
            "The meeting did not say. [00:15]",
            "This meeting does not say. The transcript does not say.",
            "This meeting does not say. You meet again next week at the same time [01:30].",
            "This meeting does not say. Marta owns the rollout [01:30].",
            "This meeting does not say. The release is blocked [01:30].",
            "This meeting does not say. The meeting is called \"Meeting\".",
        ]
        let coordinator = makeCoordinator()
        await coordinator.start()

        for refusal in refusals {
            await summaryModel.answerQuestions(with: [refusal, "Line: …\nAnswer: \(refusal)"])
            try await ask("Who owns the Android release in this meeting?", about: meeting.id, in: coordinator)
            let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences, [], refusal)
            XCTAssertEqual(coordinator.asks.answers[meeting.id]?.emptyText, "This meeting does not say.")
        }
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("not_said"))
    }

    func testAnAnswerWithAFactIsNoRefusal() async throws {
        let meeting = try await transcribedMeeting()
        let replies: [(text: String, sentences: [String], times: [Int?])] = [
            ("Nobody mentioned the web.", ["Nobody mentioned the web."], [nil]),
            ("They did not have approval for the web release.", ["They did not have approval for the web release."], [nil]),
            ("The fee was not specified in the contract.", ["The fee was not specified in the contract."], [nil]),
            (
                "The Android release ships on Thursday, although the meeting notes do not specify the hour [00:45].",
                ["The Android release ships on Thursday, although the meeting notes do not specify the hour."],
                [45]
            ),
            (
                "The Android release ships on Thursday, the exact time is not mentioned in the provided transcript [00:45].",
                ["The Android release ships on Thursday, the exact time is not mentioned in the provided transcript."],
                [45]
            ),
            (
                "The Android release ships on Thursday while the exact time is not mentioned in the provided transcript [00:45].",
                ["The Android release ships on Thursday while the exact time is not mentioned in the provided transcript."],
                [45]
            ),
            (
                "The Android release ships on Thursday though the exact time is not mentioned in the provided transcript [00:45].",
                ["The Android release ships on Thursday though the exact time is not mentioned in the provided transcript."],
                [45]
            ),
            (
                "The Android release ships on Thursday whereas the exact time is not mentioned in the provided transcript [00:45].",
                ["The Android release ships on Thursday whereas the exact time is not mentioned in the provided transcript."],
                [45]
            ),
            (
                "The Android release ships on Thursday — the exact time is not mentioned in the provided transcript [00:45].",
                ["The Android release ships on Thursday — the exact time is not mentioned in the provided transcript."],
                [45]
            ),
            (
                "The meeting notes do not specify the hour, although the Android release ships on Thursday [00:45].",
                ["The meeting notes do not specify the hour, although the Android release ships on Thursday."],
                [45]
            ),
            (
                "The transcript does not mention a date for the web and confirms that the Android release ships on Thursday [00:45].",
                ["The transcript does not mention a date for the web and confirms that the Android release ships on Thursday."],
                [45]
            ),
            ("The Android release ships on Thursday [99:  59], [h:00:45", ["The Android release ships on Thursday"], [45]),
            ("[00:45 2 releases ship on Thursday.", ["2 releases ship on Thursday."], [45]),
            ("Next week [1: 00:45].", ["Next week."], [90]),
            ("This meeting does not say.\n- We ship the Android release on Thursday [00:45, 01:30].", ["We ship the Android release on Thursday."], [45]),
            ("This meeting does not say. The Android release ships on Thursday [01:30].", ["The Android release ships on Thursday."], [45]),
            ("The pricing copy is not ready [01:00]. The pricing copy is not ready [01:15].", ["The pricing copy is not ready."], [60]),
            ("- We ship the Android release on Thursday [mm:ss] [00:45]\n- Legal approved the pricing copy [meeting]. [end of notes]", ["We ship the Android release on Thursday", "Legal approved the pricing copy."], [45, 75]),
            ("- We ship the Android release on Thursday [00:45] [Part 2]\n- Legal approved the pricing copy [Part 1].\n- Priya owns [Part 2] of the pricing page copy [01:00].", ["We ship the Android release on Thursday", "Legal approved the pricing copy.", "Priya owns [Part 2] of the pricing page copy."], [45, 75, 60]),
            ("* [00:45]: We ship the Android release on Thursday.\n- [01:00] : Priya owns the pricing page copy.\n[01:15]:", ["We ship the Android release on Thursday.", "Priya owns the pricing page copy."], [45, 60]),
            (
                "you ship the Android release on Thursday. [00:45] they approved 400 dollars for the video [00:15].",
                ["You ship the Android release on Thursday.", "They approved 400 dollars for the video."],
                [45, 15]
            ),
            ("Das Android-Release kommt am 28. Januar [00:45].", ["Das Android-Release kommt am 28. Januar."], [45]),
            ("28. Januar: Das Android-Release kommt [00:45].", ["28. Januar: Das Android-Release kommt."], [45]),
            (
                "The Android release ships with option 2. Jan owns the pricing page copy [01:00].",
                ["The Android release ships with option 2.", "Jan owns the pricing page copy."],
                [45, 60]
            ),
        ]
        let coordinator = makeCoordinator()
        await coordinator.start()

        for reply in replies {
            await summaryModel.answerQuestions(with: [reply.text, "Line: …\nAnswer: The Android release ships on Thursday [00:45]."])
            try await ask("When does the web release ship?", about: meeting.id, in: coordinator)
            let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

            XCTAssertTrue(answered)
            let sentences = coordinator.asks.answers[meeting.id]?.answer.sentences
            XCTAssertEqual(sentences?.map(\.text), reply.sentences)
            XCTAssertEqual(sentences?.map(\.cite?.seconds), reply.times)
        }
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, replies.map { _ in .answer })
    }

    func testABroadQuestionShowsTheFactsAfterThePhrase() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["This meeting does not say.\n- We ship the Android release on Thursday [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide in this meeting?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        XCTAssertEqual(
            coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.text),
            ["We ship the Android release on Thursday."],
            "each fact is about a question that names no subject"
        )
    }

    func testABroadQuestionThatTheModelRefusesShowsAnySecondAnswerFromTheMeeting() async throws {
        let meeting = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, second, sentences) in [
            ("What did we decide?", "We ship on Thursday.", ["We ship on Thursday."]),
            ("What did we decide?", "The release sync was short.", []),
            ("What did we decide so far?", "We ship on Thursday.", ["We ship on Thursday."]),
        ] {
            await summaryModel.answerQuestions(with: ["This meeting does not say.", "Line: …\nAnswer: \(second)"])
            try await ask(question, about: meeting.id, in: coordinator)
            let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

            XCTAssertTrue(answered)
            XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.text), sentences)
        }
    }

    func testABroadQuestionAboutAMeetingThatDoesNotFitReadsEveryPart() async throws {
        let release = "We ship the Android release on Thursday."
        let meeting = try await transcribedMeeting(Self.longTalk(242, saying: release, at: 220))
        await summaryModel.answerQuestions(with: [
            "They made point 4 [01:00].",
            "You ship the Android release on Thursday [55:00].",
            "They made point 4 [01:00]. You ship the Android release on Thursday [55:00].",
            "This meeting does not say.",
            "This meeting does not say.",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        XCTAssertEqual(kinds, [.answer, .answer, .answer], "a request for each part, then one that joins their answers")
        guard inputs.count == 3 else { return XCTFail("three requests") }
        XCTAssertTrue(inputs[0].contains("This is part 1 of the 2 parts of the transcript."))
        XCTAssertTrue(inputs[1].contains("This is part 2 of the 2 parts of the transcript."))
        XCTAssertTrue(inputs[1].contains("[55:00] User: \(release)"))
        XCTAssertEqual(Self.points(in: inputs[0]) + Self.points(in: inputs[1]), Array(1 ... 219) + Array(221 ... 242), "each line is read once, in time order")
        XCTAssertTrue(inputs[2].contains("Part 1:\nThey made point 4. [01:00]\n\nPart 2:\nYou ship the Android release on Thursday. [55:00]"), "each fact keeps its time")
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.cite?.seconds), [60, 3300])

        try await ask("What questions are still open?", about: meeting.id, in: coordinator)
        let refused = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id]?.request == .question("What questions are still open?") }

        XCTAssertTrue(refused)
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences, [])
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.emptyText, MeetingAnswerPrompt.notSaid, "the model read the whole transcript")
    }

    func testWhatDidIMissOfAMeetingThatDoesNotFitListsThePointsOfEachPart() async throws {
        let meeting = try await transcribedMeeting(Self.longTalk(242, saying: "Tom sends the draft on Friday.", at: 220))
        let sync = calendarEvent("Release sync", in: -3_600, people: ["Priya Shah", "Arjun Rao"])
        _ = try await store.update(meeting.id) { $0.event = sync }
        let points = [4, 8, 12, 16, 20]
        await summaryModel.answerQuestions(with: [
            "Here are the 5 most important points:\n" + points.map { "- They made point \($0) [0\($0 / 4):00].\n" }.joined() + "\nYou will make point 24 [06:00].",
            "This meeting does not say.\n- Tom sends the draft on Friday [55:00].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did I miss?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let inputs = await summaryModel.inputs
        XCTAssertEqual(inputs.map(askedQuestion), ["What are the 5 most important points?", "What are the 5 most important points?"], "a request for each part, and no join: a small model keeps mostly the points of the first part")
        XCTAssertTrue(inputs.allSatisfy { $0.contains("<meeting>\nThe meeting is called \"Release sync\".\n</meeting>") }, "a small model counts the people and the day among the points")
        let answer = coordinator.asks.answers[meeting.id]?.answer
        XCTAssertEqual(answer?.sentences.map(\.text), points.map { "They made point \($0)." } + ["Tom sends the draft on Friday."], "no heading, and only the 5 points that the request asks for")
        XCTAssertEqual(answer?.sentences.map(\.cite?.seconds), [60, 120, 180, 240, 300, 3300])
        XCTAssertEqual(answer?.sentences.allSatisfy { $0.start == .item }, true)
    }

    func testABroadQuestionWithLongNotesGivesTheFirstPartMoreLines() async throws {
        let meeting = try await transcribedMeeting(Self.longTalk(242))
        try await store.saveNotes((1 ... 325).map { "Detail \($0)." }.joined(separator: " "), for: meeting.id)
        await summaryModel.answerQuestions(with: ["This meeting does not say.", "This meeting does not say."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        XCTAssertEqual(kinds, [.answer, .answer], "two parts, with the notes in the second")
        guard inputs.count == 2 else { return XCTFail("two requests") }
        XCTAssertFalse(inputs[0].contains("Detail 1."))
        XCTAssertTrue(inputs[1].contains("This is part 2 of the 2 parts of the transcript.") && inputs[1].contains("Detail 325."))
        XCTAssertGreaterThan(Self.points(in: inputs[0]).count, Self.points(in: inputs[1]).count, "the part with the notes holds fewer lines")
    }

    func testABroadQuestionAboutAMeetingOfMoreThanTwoPartsReadsFoundLines() async throws {
        let meeting = try await transcribedMeeting(Self.longTalk(300))
        await summaryModel.answerQuestions(with: ["This meeting does not say."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.searchWords, .answer], "three parts take too long: the lines that the question finds, as for other questions")
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.emptyText, "No answer found. Suniye read only part of the transcript. Try other words.")
    }

    func testABroadQuestionReadsFoundLinesWhenTheModelCutsTheReplyOfAPart() async throws {
        let meeting = try await transcribedMeeting(Self.longTalk(242))
        await summaryModel.answerQuestions(with: [.failure(.failed(.truncated)), .success("This meeting does not say.")])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered, "not a failure: \(String(describing: coordinator.asks.failures[meeting.id]?.error))")
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.answer, .searchWords, .answer], "the first part, then the lines that the question finds")
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.emptyText, "No answer found. Suniye read only part of the transcript. Try other words.")
    }

    func testABroadQuestionReadsFoundLinesWhenTheAnswersOfThePartsDoNotFitOneRequest() async throws {
        let meeting = try await transcribedMeeting(Self.longTalk(242))
        let long = { (point: Int, time: String) in "They made point \(point)" + String(repeating: " and so on", count: 600) + " [\(time)]." }
        await summaryModel.answerQuestions(with: [long(4, "01:00"), long(220, "55:00"), "This meeting does not say."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered, "not a failure: \(String(describing: coordinator.asks.failures[meeting.id]?.error))")
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.answer, .answer, .searchWords, .answer], "both parts, then the lines that the question finds")
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.emptyText, "No answer found. Suniye read only part of the transcript. Try other words.")
    }

    func testAFactFromTheNotesShowsWithNoTime() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: [
            "Marta approved 400 dollars for the video [00:15]. We ship the Android release on Thursday [00:45].",
            "Marta [00:15].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: meeting.id)
        let asks: [(question: String, seconds: [Int?])] = [("What did Marta approve?", [nil, 45]), ("Who approved the video?", [nil])]

        for (question, seconds) in asks {
            XCTAssertTrue(coordinator.asks.ask(
                .question(question),
                about: meeting,
                segments: segments,
                notes: "- Video: 400 dollars, approved by Marta\n- Android release on Thursday"
            ))
            let answered = await waitUntil { coordinator.asks.answers[meeting.id]?.request == .question(question) }

            XCTAssertTrue(answered)
            XCTAssertEqual(
                coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.cite?.seconds),
                seconds,
                "a small model writes a time after a fact of the notes too"
            )
        }
    }

    func testAnEnglishAnswerAboutAHindiCallKeepsItsTimesWhenTheNotesHoldItsFacts() async throws {
        let meeting = try await transcribedMeeting([
            (.them, "रिफंड का फैसला हम शुक्रवार को करेंगे।"),
            (.you, "ठीक है, मैं आज शाम तक फेल हुए ऑर्डर की सूची भेज दूँगा।"),
            (.them, "और नया डैशबोर्ड प्रिया बना रही है।"),
            (.you, "We still have to look at the design of the settings page."),
        ])
        await summaryModel.answerQuestions(with: ["This meeting does not say. The refund decision is on Friday [00:15]. Priya builds the new dashboard [00:45]. The budget is 400 dollars [01:00]."])
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: meeting.id)

        XCTAssertTrue(coordinator.asks.ask(
            .question("When do we decide about the refund?"),
            about: meeting,
            segments: segments,
            notes: "- Refund decision on Friday\n- Priya: new dashboard\n- Budget: 400 dollars"
        ))
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        XCTAssertEqual(
            coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.cite?.seconds),
            [15, 45, nil],
            "an English sentence shares no words with its Hindi line, so its time tells the line; an English line would share them"
        )
    }

    func testALineThatSharesOneWordAndAnAuxiliaryVerbDoesNotMoveATime() async throws {
        let meeting = try await transcribedMeeting([
            (.them, "Where is the release?"),
            (.you, "The tests run today."),
            (.them, "Tuesday, if they finish the review."),
            (.you, "Tuesday works for me."),
        ])
        await summaryModel.answerQuestions(with: ["The release is planned for Tuesday [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When does it ship?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        XCTAssertEqual(
            coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.cite?.seconds),
            [45],
            "the first line shares only \"is\" and \"release\" with the sentence"
        )
    }

    func testASentenceThatQuotesALineCitesItAlsoWhenTheModelWritesTheTimeOfTheReply() async throws {
        let meeting = try await transcribedMeeting([
            (.them, "Forty percent of new users drop in the onboarding, mostly on the permissions step."),
            (.you, "I think we should show a short video next to the permission, and ask for the accessibility permission later, after the first dictation."),
            (.them, "I like that. If we ask for the permission later, then the first dictation has to copy the text to the clipboard."),
            (.you, "Okay, let us try it next week."),
        ])
        await summaryModel.answerQuestions(with: ["We show a short video next to the permission and ask for the accessibility permission later, after the first dictation [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What did we decide about the permission?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        let sentence = try XCTUnwrap(coordinator.asks.answers[meeting.id]?.answer.sentences.first)
        let segments = try await coordinator.transcript(of: meeting.id)
        XCTAssertEqual(sentence.cite?.seconds, 30)
        XCTAssertEqual(sentence.cite?.segment(in: segments)?.text, "I think we should show a short video next to the permission, and ask for the accessibility permission later, after the first dictation.", "the line at 00:45 holds only some of the sentence's words")
    }

    func testAFactAboutTheMeetingItselfShowsWithNoTime() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["This was Release sync, and it took 30 minutes [00:15]. Release sync goes on in seven days [01:30]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("What was this meeting?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        XCTAssertEqual(
            coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.cite?.seconds),
            [nil, 90],
            "a small model writes the first line's time after such a fact; a sentence about a line can hold the title too"
        )
    }

    func testAnAskBeforeTheFirstWordsOfARecordingRunsNoModel() async throws {
        let coordinator = makeCoordinator()
        await coordinator.start()
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        XCTAssertTrue(coordinator.askLive(.question("What did we decide?"), notes: ""))
        let answered = await waitUntil { coordinator.asks.answers[session.id] != nil }

        XCTAssertTrue(answered)
        XCTAssertEqual(coordinator.asks.answers[session.id]?.emptyText, "Nothing is transcribed yet. Ask again in a moment.")
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [], "a model can make up an answer from an empty transcript")
    }

    func testWhileRecordingAQuestionAboutThisMomentReadsTheLastLinesAndWhatDidIMissReadsAllLines() async throws {
        let release = "The Android release ships on Thursday."
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: "Can you send the report tonight?", 0.7: "Let me look at my calendar.", 0.9: "Tonight works."])
        await summaryModel.answerQuestions(with: [
            "They asked you to send the report tonight [00:45].",
            "They asked you to send the report tonight [00:45].",
            "This meeting does not say.",
            "The Android release ships on Thursday [00:00].",
            "The Android release ships on Thursday [00:00].",
            "The Android release ships on Thursday [00:00]."
        ])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        record(you: tone(2.5, level: 0.3) + silence(42.5), them: silence(45))
        record(you: silence(40), them: tone(2.5, level: 0.5) + silence(37.5))
        record(you: tone(2.5, level: 0.7) + silence(12.5) + tone(2.5, level: 0.9) + silence(4), them: silence(21.5))
        let shown = await waitUntil { session.transcript.lines.count == 4 }

        var answers: [String: [String]] = [:]
        for question in ["what did they just say", "My audio cut out for a few seconds, what did I miss?", "What are we talking about?", "What did I miss?", "Do my notes match what they just said?"] {
            XCTAssertTrue(coordinator.askLive(.question(question), notes: "Order the cake."))
            _ = await waitUntil { coordinator.asks.answers[session.id]?.request == .question(question) }
            answers[question] = coordinator.asks.answers[session.id]?.answer.sentences.map(\.text)
        }
        let inputs = await summaryModel.inputs

        XCTAssertTrue(shown)
        XCTAssertEqual(answers, [
            "what did they just say": ["They asked you to send the report tonight."],
            "My audio cut out for a few seconds, what did I miss?": ["They asked you to send the report tonight."],
            "What are we talking about?": [release],
            "What did I miss?": [release],
            "Do my notes match what they just said?": [release]
        ])
        func count(of line: String) -> [Int] {
            inputs.map { $0.components(separatedBy: line).count - 1 }
        }
        XCTAssertEqual(count(of: "We ship the Android release"), [0, 0, 0, 1, 1, 1], "after a refusal, the Ask reads the whole transcript")
        XCTAssertEqual(count(of: "Order the cake"), [0, 0, 0, 1, 1, 1], "nobody just said the notes")
        XCTAssertEqual(count(of: "look at my calendar"), [1, 1, 1, 2, 1, 2], "a small model does not find what was said last in the whole transcript, so it stands next to the question too")
        XCTAssertEqual(count(of: "send the report tonight"), [1, 1, 1, 2, 1, 2], "the last line of the others counts, also before a long turn of the user")
        XCTAssertEqual(
            inputs.map(askedQuestion),
            ["what did they just say", "My audio cut out for a few seconds, what did I miss?", "What are we talking about?", "What are we talking about?", "What are the main points so far?", "Do my notes match what they just said?"],
            "a small model answers \"What did I miss?\" with the tasks of the user"
        )
    }

    func testInALongCallAnAskReadsTheFoundLinesAndWhatWasSaidLast() async throws {
        let numbers = "Then we looked at the numbers" + String(repeating: " and so on", count: 90) + "."
        let last = "Can you send the report tonight" + String(repeating: " and so on", count: 210) + "?"
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: last, 0.7: numbers])
        await summaryModel.answerQuestions(with: [
            "The Android release ships on Thursday [00:00].",
            "The Android release ships on Thursday [00:00]. They want the report tonight [02:37].",
        ])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        record(you: tone(2.5, level: 0.3) + silence(6.5), them: silence(9))
        for _ in 0 ..< 10 {
            record(you: tone(2.5, level: 0.7) + silence(6.5), them: silence(9))
        }
        let allFit = await waitUntil { session.transcript.lines.count == 11 }
        XCTAssertTrue(coordinator.askLive(.question("When does the release ship?"), notes: ""))
        let answeredFromAll = await waitUntil { coordinator.asks.answers[session.id] != nil }
        let all = await summaryModel.inputs.last ?? ""
        for _ in 0 ..< 2 {
            record(you: tone(2.5, level: 0.7) + silence(6.5), them: silence(9))
        }
        record(you: silence(49), them: silence(40) + tone(2.5, level: 0.5) + silence(6.5))
        let shown = await waitUntil { session.transcript.lines.count == 14 }

        XCTAssertTrue(coordinator.askLive(.question("What ships on Thursday?"), notes: ""))
        let answered = await waitUntil { coordinator.asks.answers[session.id]?.request == .question("What ships on Thursday?") }

        XCTAssertTrue(allFit)
        XCTAssertTrue(answeredFromAll)
        XCTAssertEqual(all.components(separatedBy: "looked at the numbers").count - 1, 10, "all lines count more than the last ones twice")
        XCTAssertTrue(shown)
        XCTAssertTrue(answered)
        XCTAssertEqual(coordinator.asks.answers[session.id]?.answer.sentences.map(\.cite?.seconds), [0, 157])
        XCTAssertEqual(coordinator.asks.answers[session.id]?.answer.isFromPart, true)
        let input = await summaryModel.inputs.last ?? ""
        XCTAssertEqual(input.components(separatedBy: "send the report tonight").count - 1, 1)
        XCTAssertEqual(input.components(separatedBy: "looked at the numbers").count - 1, 5, "the lines around the release, not all twelve: a long last line takes no room from them")
    }

    func testInACallThatDoesNotFitAQuestionAboutNowKeepsTheLastLines() async throws {
        let numbers = "Then we looked at the numbers" + String(repeating: " and so on", count: 250) + "."
        let budget = "Now we talk about the budget for next year."
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: budget, 0.7: numbers])
        await summaryModel.answerQuestions(with: [
            "This meeting does not say.",
            "This meeting does not say.",
            "This meeting does not say.",
            "This meeting does not say.",
        ])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        record(you: tone(2.5, level: 0.3) + silence(6.5), them: silence(9))
        for _ in 0 ..< 6 {
            record(you: tone(2.5, level: 0.7) + silence(6.5), them: silence(9))
        }
        record(you: silence(49), them: silence(40) + tone(2.5, level: 0.5) + silence(6.5))
        let shown = await waitUntil { session.transcript.lines.count == 8 }

        var answered: [Bool] = []
        for question in ["What are we talking about?", "What did we decide so far?"] {
            XCTAssertTrue(coordinator.askLive(.question(question), notes: ""))
            answered.append(await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[session.id]?.request == .question(question) })
        }
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        let answers = zip(kinds, inputs).filter { $0.0 == .answer }.map(\.1)

        XCTAssertTrue(shown)
        XCTAssertEqual(answered, [true, true])
        guard answers.count == 4 else { return XCTFail("four answer requests, not \(answers.count)") }
        XCTAssertEqual(answers[0].components(separatedBy: "looked at the numbers").count - 1, 0, "first what was said just now")
        XCTAssertFalse(answers[1].contains("This is part 1 of the 2 parts of the transcript."), "a question about this moment reads no part without the last lines")
        XCTAssertTrue(answers[1].contains(budget))
        XCTAssertTrue(answers[2].contains("This is part 1 of the 2 parts of the transcript."), "a question about the whole call so far reads the parts")
        XCTAssertTrue(answers[3].contains("This is part 2 of the 2 parts of the transcript."))
    }

    func testAfterACallWhatDidIMissAsksOnlyAModelOnTheMacForTheMainPoints() async throws {
        let meeting = try await transcribedMeeting()
        let answer = "The Android release ships on Thursday."
        await summaryModel.answerQuestions(with: [answer, answer, answer])
        await hostedSummaryModel.answerQuestions(with: [answer])
        let coordinator = makeCoordinator()
        await coordinator.start()

        for (question, model) in [("What did I miss?", MeetingSummaryModelChoice.automatic), ("Who offered to catch me up?", .automatic), ("What did they just say?", .automatic), ("Catch me up", .apiEndpoint)] {
            coordinator.updateSettings { $0.summaryModel = model }
            try await ask(question, about: meeting.id, in: coordinator)
            let answered = await waitUntil { coordinator.asks.answers[meeting.id]?.request == .question(question) }
            XCTAssertTrue(answered)
        }

        let onTheMac = await summaryModel.inputs
        let hosted = await hostedSummaryModel.inputs
        XCTAssertEqual(onTheMac.map(askedQuestion), ["What are the main points?", "Who offered to catch Alex up?", "What did they just say?"])
        XCTAssertEqual(hosted.map(askedQuestion), ["Catch me up"])
    }

    func testOnlyAModelOnTheMacReadsWhomTheEventInvites() async throws {
        let meeting = try await transcribedMeeting()
        let release = calendarEvent("Release sync", in: -3_600, people: ["Priya Shah", "Arjun Rao"])
        _ = try await store.update(meeting.id) { $0.event = release }
        let answer = "The meeting is called Release sync."
        await summaryModel.answerQuestions(with: [answer])
        await hostedSummaryModel.answerQuestions(with: [answer])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("Who was in this meeting?", about: meeting.id, in: coordinator)
        let onTheMac = await waitUntil { coordinator.asks.answers[meeting.id]?.engine.isOnDevice == true }
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await ask("Who was in this meeting?", about: meeting.id, in: coordinator)
        let hosted = await waitUntil { coordinator.asks.answers[meeting.id]?.engine == .apiEndpoint }

        XCTAssertTrue(onTheMac && hosted)
        let local = await summaryModel.inputs
        let sent = await hostedSummaryModel.inputs
        for input in [local.last, sent.last] {
            XCTAssertEqual(input?.contains("The meeting is called \"Release sync\""), true)
            XCTAssertEqual(input?.contains("took 30 min."), true)
        }
        XCTAssertEqual(local.last?.contains("Invited: Priya Shah, Arjun Rao."), true, "the user is not in the list")
        XCTAssertEqual(sent.last?.contains("Arjun"), false, "the consent text for a hosted model names no people")
    }

    func testAnAskThroughTheAPIEndpointGoesOnlyToTheHostThatTheUserAgreedTo() async throws {
        let question = "When do we ship the Android release?"
        let release = "We ship the Android release on Thursday."
        let meeting = try await transcribedMeeting(Self.longTalk(242, saying: release, at: 20))
        let coordinator = try await useAPIEndpoint("https://provider.example/v1/chat/completions", key: "sk-flow", model: "vendor/model")
        let endpoint = ChatEndpoint(reply: "You ship the Android release on Thursday [05:00].")

        try await ask(question, about: meeting.id, in: coordinator)
        _ = await waitUntil { coordinator.asks.answers[meeting.id] != nil }
        let answer = coordinator.asks.answers[meeting.id]
        coordinator.updateSettings { $0.apiSummaryAgreedHost = "api.example.com" }
        try await ask(question, about: meeting.id, in: coordinator)
        let refused = await waitUntil { coordinator.asks.failures[meeting.id]?.error == .failed(.notSetUp) }

        XCTAssertEqual(answer?.answer.sentences.map(\.cite?.seconds), [300])
        XCTAssertTrue(refused)
        XCTAssertEqual(endpoint.requests.count, 1, "no text goes to a host without the user's agreement")
        let request = try XCTUnwrap(endpoint.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://provider.example/v1/chat/completions")
        XCTAssertEqual(request.authorization, "Bearer sk-flow")
        XCTAssertEqual(Set(request.body.keys), ["model", "messages"], "reasoning models refuse a temperature, and an output limit counts their reasoning")
        XCTAssertEqual(request.body["model"] as? String, "vendor/model")
        let instructions = try XCTUnwrap(request.content(of: "system"))
        XCTAssertFalse(instructions.isEmpty)
        XCTAssertFalse(instructions.contains(release), "the transcript is no instruction")
        let sent = try XCTUnwrap(request.content(of: "user"))
        XCTAssertTrue(sent.contains(question))
        XCTAssertTrue(sent.contains(release))
        XCTAssertEqual(Self.points(in: sent), (1 ... 242).filter { $0 != 20 }, "a hosted model reads the whole transcript")
    }

    func testAFailureOfTheAPIEndpointSaysItsCause() async throws {
        let meeting = try await transcribedMeeting()
        let coordinator = try await useAPIEndpoint("https://openrouter.ai/api/v1/chat/completions", key: "sk-flow", model: "vendor/model")
        let replies: [(status: Int, reply: String, finishReason: String, cause: MeetingSummaryFailure)] = [
            (401, "No auth credentials found", "stop", .keyRejected),
            (429, "Rate limit exceeded", "stop", .serviceError),
            (200, "We ship the Android", "length", .truncated),
        ]

        for reply in replies {
            _ = ChatEndpoint(reply: reply.reply, finishReason: reply.finishReason, statusCode: reply.status)
            try await ask("When do we ship?", about: meeting.id, in: coordinator)
            let failed = await waitUntil { coordinator.asks.failures[meeting.id]?.error == .failed(reply.cause) }

            XCTAssertTrue(failed, "\(reply.cause), not \(String(describing: coordinator.asks.failures[meeting.id]?.error))")
        }
    }

    func testAnEmptyReplyIsAFailureAndNoAnswer() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["[00:45]"])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When do we ship?", about: meeting.id, in: coordinator)
        let failed = await waitUntil { coordinator.asks.failures[meeting.id] != nil }

        XCTAssertTrue(failed)
        XCTAssertEqual(coordinator.asks.failures[meeting.id]?.error, .failed(.empty))
        XCTAssertNil(coordinator.asks.answers[meeting.id])
    }

    func testAnAskGoesBeforeTheSummaryOnItsModelAndADictationHoldsBoth() async throws {
        let summarizing = try await transcribedMeeting(status: .summarizing)
        let asked = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()
        _ = await waitUntil { await self.summaryModel.waiting }

        try await ask("When do we ship the Android release?", about: asked.id, in: coordinator)
        _ = await waitUntil { await self.summaryModel.kinds.count == 2 }
        coordinator.dictationChanged(active: true)
        let held = await waitUntil { await !self.summaryModel.waiting }
        await summaryModel.open()
        try await Task.sleep(for: .milliseconds(50))
        let kindsWhileHeld = await summaryModel.kinds
        coordinator.dictationChanged(active: false)
        let answered = await waitUntil { coordinator.asks.answers[asked.id] != nil }
        let summarized = await waitUntil { coordinator.record(summarizing.id)?.status == .done }

        XCTAssertTrue(held)
        XCTAssertTrue(answered)
        XCTAssertTrue(summarized)
        XCTAssertEqual(kindsWhileHeld, [.part(number: 1, count: 1), .answer], "nothing runs on the Mac during the dictation")
        let kinds = await summaryModel.kinds
        let mostAtOnce = await summaryModel.mostAtOnce
        XCTAssertEqual(
            kinds,
            [.part(number: 1, count: 1), .answer, .answer, .part(number: 1, count: 1), .overview],
            "the Ask starts again, then the summary goes on"
        )
        XCTAssertEqual(mostAtOnce, 1, "the Ask and the summary never use the model at one time")
        XCTAssertEqual(host.idleCount, 1, "Magic Format warms its prompt once, at the end")
    }

    func testACancelledAskDuringADictationNeverShows() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        _ = await waitUntil { await self.summaryModel.waiting }
        coordinator.dictationChanged(active: true)
        _ = await waitUntil { await !self.summaryModel.waiting }
        coordinator.asks.cancel()
        await summaryModel.open()
        coordinator.dictationChanged(active: false)
        try await Task.sleep(for: .milliseconds(100))

        let kinds = await summaryModel.kinds
        let stored = await store.answer(of: meeting.id)
        XCTAssertEqual(kinds, [.answer], "the question never runs again")
        XCTAssertNil(coordinator.asks.working)
        XCTAssertNil(coordinator.asks.answers[meeting.id])
        XCTAssertNil(stored)
        XCTAssertEqual(host.idleCount, 1, "the Ask used the model, so Magic Format warms its prompt once")
    }

    func testASecondQuestionReplacesTheFirst() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["Priya owns the pricing page copy [01:00]."])
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        _ = await waitUntil { await self.summaryModel.waiting }
        try await ask("Who owns the pricing page copy?", about: meeting.id, in: coordinator)
        await summaryModel.open()
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered)
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.request, .question("Who owns the pricing page copy?"))
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        XCTAssertEqual(kinds, [.answer, .answer])
        XCTAssertTrue(inputs.last?.contains("Question: Who owns the pricing page copy?") == true)
        await coordinator.textSaves.finish(meeting.id)
        let stored = await store.answer(of: meeting.id)
        XCTAssertEqual(stored?.request, .question("Who owns the pricing page copy?"))
    }

    func testTrashingAMeetingDuringItsAskSavesNoAnswerAndTheSummaryRunsNext() async throws {
        let asked = try await transcribedMeeting()
        let summarizing = try await transcribedMeeting()
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When do we ship the Android release?", about: asked.id, in: coordinator)
        _ = await waitUntil { await self.summaryModel.waiting }
        await coordinator.regenerate(summarizing.id)
        try await coordinator.moveToTrash(asked.id)
        await summaryModel.open()
        let summarized = await waitUntil { coordinator.record(summarizing.id)?.status == .done }

        XCTAssertTrue(summarized)
        XCTAssertNil(coordinator.asks.working)
        XCTAssertNil(coordinator.asks.answers[asked.id])
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.answer, .part(number: 1, count: 1), .overview])
    }

    func testAHostedAskRunsDuringADictation() async throws {
        let meeting = try await transcribedMeeting()
        await hostedSummaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }

        coordinator.dictationChanged(active: true)
        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(answered, "a hosted model uses nothing that the dictation needs")
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.engine, .apiEndpoint)
        let onDevice = await summaryModel.kinds
        XCTAssertEqual(onDevice, [])
        XCTAssertEqual(host.idleCount, 0, "no on-device work ran")
        coordinator.dictationChanged(active: false)
    }

    func testATranscriptEditAfterAnAnswerShowsTheNoticeAndAskAgainClearsIt() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: [
            "We ship the Android release on Thursday [00:45].",
            "We ship the Android release on Friday [00:45].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()
        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        _ = await waitUntil { coordinator.asks.answers[meeting.id] != nil }
        let segments = try await coordinator.transcript(of: meeting.id)
        let line = try XCTUnwrap(segments.first { $0.text.contains("Android") })

        try await coordinator.editTranscript(meeting.id, texts: [line.id: "We ship the Android release on Friday."], deleteEmpty: true)
        let edited = try await coordinator.transcript(of: meeting.id)
        let changes = try XCTUnwrap(coordinator.asks.answers[meeting.id]).changes(notes: "", segments: edited, speakerLabels: meeting.speakerLabels)
        _ = coordinator.asks.ask(.question("When do we ship the Android release?"), about: meeting, segments: edited, notes: "")
        let again = await waitUntil { coordinator.asks.answers[meeting.id]?.answer.sentences.first?.text.contains("Friday") == true }

        XCTAssertEqual(changes.answerMessage, "The transcript changed after this answer.")
        XCTAssertTrue(again)
        let after = try XCTUnwrap(coordinator.asks.answers[meeting.id]).changes(notes: "", segments: edited, speakerLabels: meeting.speakerLabels)
        XCTAssertNil(after.answerMessage)
    }

    func testATranscriptEditThatCannotReadTheTranscriptLeavesTheFileAsItIs() async throws {
        let meeting = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: meeting.id)
        let line = try XCTUnwrap(segments.first)
        let file = store.folder(for: meeting.id).appendingPathComponent("segments.jsonl")
        let before = try Data(contentsOf: file)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        var failure: Error?
        do {
            try await coordinator.editTranscript(meeting.id, texts: [line.id: "We ship the Android release on Friday."], deleteEmpty: true)
        } catch {
            failure = error
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        XCTAssertEqual(failure as? MeetingStore.StoreError, .unreadableTranscript, "the page's save hears that the edit is not saved")
        XCTAssertEqual(try Data(contentsOf: file), before, "an edit that cannot read the transcript writes nothing")
        XCTAssertNil(coordinator.record(meeting.id)?.transcriptEditedAt)
        let shown = try await coordinator.transcript(of: meeting.id)
        XCTAssertEqual(shown, segments)
    }

    func testATranscriptChangeDuringAnAskStopsIt() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: meeting.id)
        let android = try XCTUnwrap(segments.first { $0.text.contains("Android") })
        let other = try XCTUnwrap(segments.first { $0.id != android.id })
        let typed = segments.map { $0.id == android.id ? $0.withText("We ship the Android release on Friday.") : $0 }

        _ = coordinator.asks.ask(.question("When do we ship the Android release?"), about: meeting, segments: typed, notes: "")
        try await coordinator.editTranscript(meeting.id, texts: [android.id: "We ship the Android release on Friday."], deleteEmpty: true)
        let afterOwnEdit = coordinator.asks.working?.meetingID
        try await coordinator.editTranscript(meeting.id, texts: [other.id: "Let us start."], deleteEmpty: true)
        let afterOtherEdit = coordinator.asks.working
        await summaryModel.open()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(afterOwnEdit, meeting.id, "the save of an edit that the Ask read changes nothing")
        XCTAssertNil(afterOtherEdit, "an edit that the Ask did not read stops it")
        XCTAssertNil(coordinator.asks.answers[meeting.id])
        XCTAssertNil(coordinator.asks.failures[meeting.id])
    }

    func testALineThatShowsAfterAnAskWhileRecordingIsNoChangeButAnEditOfALineThatItReadIs() async throws {
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: "Them speaks here."])
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:00]."])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        record(you: tone(2.5, level: 0.3) + silence(4), them: silence(6.5))
        let shown = await waitUntil { session.transcript.lines.count == 1 }

        await engine.close()
        record(you: silence(6.5), them: tone(2.5, level: 0.5) + silence(4))
        let held = await waitUntil { await self.engine.waiting }
        XCTAssertTrue(coordinator.askLive(.question("When do we ship the Android release?"), notes: ""))
        let answered = await waitUntil { coordinator.asks.answers[session.id] != nil }
        await engine.open()
        let lateShown = await waitUntil { session.transcript.lines.count == 2 }
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(session.id)?.status.hasFinalTranscript == true }
        let final = try await coordinator.transcript(of: session.id)
        let saved = try XCTUnwrap(coordinator.asks.answers[session.id])
        let labels = coordinator.record(session.id)?.speakerLabels
        let read = try XCTUnwrap(final.first { $0.track == .you })
        let late = try XCTUnwrap(final.first { $0.track == .them })
        try await coordinator.editTranscript(session.id, texts: [read.id: "We ship the Android release on Friday."], deleteEmpty: true)
        let edited = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(shown)
        XCTAssertTrue(held)
        XCTAssertTrue(answered)
        XCTAssertTrue(lateShown)
        XCTAssertTrue(finished)
        XCTAssertEqual(final.map(\.text), ["We ship the Android release on Thursday.", "Them speaks here."])
        XCTAssertLessThanOrEqual(late.audioEnd, try XCTUnwrap(saved.cutoff), "the line that showed after the Ask ends before its time")
        XCTAssertEqual(saved.changes(notes: "", segments: final, speakerLabels: labels), [], "the Ask did not read the line that showed after it")
        XCTAssertEqual(saved.changes(notes: "", segments: edited, speakerLabels: labels).answerMessage, "The transcript changed after this answer.")
    }

    func testAShortReplyInsideACallLineThatAnAskWhileRecordingReadIsNoChange() async throws {
        callOnSpeakers = true
        useWords([0.3: "We ship the Android release on Thursday.", 0.5: "Them speaks here."])
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:00]."])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        push(you: silence(2), them: tone(4, level: 0.5) + silence(4))
        let shown = await waitUntil { session.transcript.lines.map(\.track) == [.them] }
        await engine.close()
        you.push(tone(1.5, level: 0.3) + silence(4.5))
        clock += 8
        let held = await waitUntil { await self.engine.waiting }
        XCTAssertTrue(coordinator.askLive(.question("When do we ship the Android release?"), notes: ""))
        let answered = await waitUntil { coordinator.asks.answers[session.id] != nil }
        await engine.open()
        let lateShown = await waitUntil { session.transcript.lines.count == 2 }
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(session.id)?.status.hasFinalTranscript == true }
        let final = try await coordinator.transcript(of: session.id)
        let saved = try XCTUnwrap(coordinator.asks.answers[session.id])

        XCTAssertTrue(shown)
        XCTAssertTrue(held)
        XCTAssertTrue(answered)
        XCTAssertTrue(lateShown)
        XCTAssertTrue(finished)
        XCTAssertEqual(final.map(\.text), ["Them speaks here.", "We ship the Android release on Thursday."])
        XCTAssertLessThan(try XCTUnwrap(final.last).audioEnd, try XCTUnwrap(final.first).audioEnd, "the reply ends inside the call line")
        XCTAssertEqual(
            saved.changes(notes: "", segments: final, speakerLabels: coordinator.record(session.id)?.speakerLabels),
            [],
            "a reply that ends inside the line that the Ask read, and showed after the Ask, is no change"
        )
    }

    func testAModelThatDoesNotStartShowsItsFailureAndTryAgainAsksAgain() async throws {
        let meeting = try await transcribedMeeting()
        let other = try await transcribedMeeting()
        await summaryModel.fail(with: .notReady)
        await summaryModel.answerQuestions(with: [
            "We ship the Android release on Thursday [00:45].",
            "We ship the Android release on Thursday [00:45].",
        ])
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        let working = coordinator.asks.working?.meetingID == meeting.id
        await summaryModel.open()
        let failed = await waitUntil { coordinator.asks.failures[meeting.id] != nil }
        let error = try XCTUnwrap(coordinator.asks.failures[meeting.id]?.error)
        await summaryModel.succeed()
        try await ask("When do we ship the Android release?", about: other.id, in: coordinator)
        _ = await waitUntil { coordinator.asks.answers[other.id] != nil }
        let keptFailure = coordinator.asks.failures[meeting.id] != nil
        try await tryAgain(meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        XCTAssertTrue(working, "the page shows \"Reading the transcript…\" while the model starts")
        XCTAssertTrue(failed)
        XCTAssertTrue(keptFailure, "an Ask about another meeting leaves the failure and its Try Again")
        XCTAssertEqual(error.cause(hosted: false), "The model is not ready.")
        XCTAssertEqual(error.actions(hosted: false, canRunOnThisMac: true), [.tryAgain])
        XCTAssertTrue(answered)
        XCTAssertEqual(event("meeting_asked")?["outcome"], .label("answered"))
        XCTAssertTrue(analytics.trackedEvents.contains { $0.name == "meeting_asked" && $0.props["reason"] == .label("not_ready") })
    }

    func testTryAgainAfterAHostedAskFailedAsksTheModelThatTheSettingsNameNow() async throws {
        let meeting = try await transcribedMeeting()
        let question = "When do we ship the Android release?"
        await hostedSummaryModel.fail(with: .network)
        await summaryModel.answerQuestions(with: [
            "We ship the Android release on Thursday [00:45].",
            "We ship the Android release on Thursday [1 00:45].",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await ask(question, about: meeting.id, in: coordinator)
        let failed = await waitUntil { coordinator.asks.failures[meeting.id] != nil }
        coordinator.updateSettings { $0.summaryModel = .automatic }
        let sentBefore = await hostedSummaryModel.inputs.count
        try await tryAgain(meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }
        let sentAfterRetry = await hostedSummaryModel.inputs.count

        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
        let libraryFailed = await waitUntil { coordinator.asks.libraryFailure != nil }
        coordinator.updateSettings { $0.summaryModel = .automatic }
        let sentBeforeLibrary = await hostedSummaryModel.inputs.count
        await coordinator.tryAgainLibrary()
        let libraryAnswered = await waitUntil { coordinator.asks.libraryAnswer != nil }
        let sentAfter = await hostedSummaryModel.inputs.count
        let local = await summaryModel.inputs

        XCTAssertTrue(failed)
        XCTAssertTrue(answered)
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.engine.isOnDevice, true, "Try Again of a meeting page asks the model of the settings")
        XCTAssertTrue(libraryFailed)
        XCTAssertTrue(libraryAnswered)
        XCTAssertEqual(sentBefore, sentAfterRetry, "no request of the meeting's Try Again goes to the hosted service")
        XCTAssertEqual(sentBeforeLibrary, sentAfter, "no request of Try Again in Ask your meetings goes to the hosted service")
        XCTAssertEqual(local.filter { $0.contains(question) }.count, 2)
    }

    func testTryAgainAsksOverTheNotesAsTheyAreNow() async throws {
        let meeting = try await transcribedMeeting()
        let question = "When do we ship the Android release?"
        try await store.saveNotes("Offer Dana 140k.", for: meeting.id)
        await summaryModel.fail(with: .notReady)
        await hostedSummaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask(question, about: meeting.id, in: coordinator)
        let failed = await waitUntil { coordinator.asks.failures[meeting.id] != nil }
        try await store.saveNotes("Ship on Thursday.", for: meeting.id)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        let asked = try await tryAgain(meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }
        let inputs = await hostedSummaryModel.inputs
        let input = try XCTUnwrap(inputs.last)
        XCTAssertFalse(inputs.contains { $0.contains("140k") }, "no hosted request holds the deleted notes")

        XCTAssertTrue(failed)
        XCTAssertTrue(asked)
        XCTAssertTrue(answered)
        XCTAssertTrue(input.contains("Ship on Thursday."))
        XCTAssertTrue(input.contains("Question: \(question)\n"))
    }

    func testTheLinesThatAModelUsedDoNotShowBelowTheAnswerAndAListOfPeopleStays() async throws {
        let meeting = try await transcribedMeeting()
        let interviews = try await transcribedMeeting(daysAgo: 1, [(.them, "You and Tom conduct the interviews.")])
        await summaryModel.answerQuestions(with: [
            "Priya owns the pricing page copy [01:00].\n[00:15] Others\n[00:45] User\n[01:00] Others",
            "There are two interviewers.\n[00:15] You\n[00:15] Others",
            "The interviewers:\nTom [00:15]\n[00:15] You",
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        try await ask("Who owns the pricing page copy?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }
        try await ask("Who are the interviewers?", about: interviews.id, in: coordinator)
        let named = await waitUntil { coordinator.asks.answers[interviews.id] != nil }
        let people = coordinator.asks.answers[interviews.id]?.answer.sentences.map(\.text)
        try await ask("Who conducts the interviews?", about: interviews.id, in: coordinator)
        let listed = await waitUntil { coordinator.asks.answers[interviews.id]?.request == .question("Who conducts the interviews?") }

        XCTAssertTrue(answered && named && listed)
        XCTAssertEqual(coordinator.asks.answers[meeting.id]?.answer.sentences.map(\.text), ["Priya owns the pricing page copy."])
        XCTAssertEqual(people, ["There are two interviewers.", "You", "They"])
        XCTAssertEqual(coordinator.asks.answers[interviews.id]?.answer.sentences.map(\.text), ["The interviewers:", "Tom", "You"])
    }

    func testAskYourMeetingsFindsTheLineByTheQuestionsWordsWhenTheTopicAndTheSearchWordsFail() async throws {
        let meeting = try await transcribedMeeting()
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The office move is in March.")])
        await summaryModel.failWords(with: .modelError)
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        guard case let .answer(answer)? = coordinator.asks.libraryAnswer?.content else { return XCTFail("an answer") }
        XCTAssertEqual(answer.sentences.first?.cite?.meetingID, meeting.id)
        XCTAssertEqual(answer.sentences.first?.cite?.seconds, 45)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.topic, .searchWords, .answer])
    }

    func testAskYourMeetingsFindsNoLineByAPartOfAHindiWord() async throws {
        _ = try await transcribedMeeting([(.them, "चाबी मेरे पास है.")])
        _ = try await transcribedMeeting(daysAgo: 1, [(.them, "The office move is in March.")])
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertTrue(coordinator.askLibrary(.question("पैसा कब मिलेगा?"), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer != nil }

        XCTAssertTrue(answered)
        let kinds = await summaryModel.kinds
        XCTAssertFalse(kinds.contains(.answer), "\"पास\" is no \"पैसा\", so no line goes to the model")
    }

    func testAddToNotesAppendsTheAnswerAndItStaysUpToDate() async throws {
        let meeting = try await transcribedMeeting()
        try await store.saveNotes("Agenda", for: meeting.id)
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()
        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        _ = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        try await coordinator.asks.addToNotes(meeting.id)
        let notes = try await coordinator.notes(of: meeting.id)
        let segments = try await coordinator.transcript(of: meeting.id)
        let added = try XCTUnwrap(coordinator.asks.answers[meeting.id])
        let typed = added.changes(notes: notes + "\n\nCall Priya.", segments: segments, speakerLabels: meeting.speakerLabels)

        XCTAssertEqual(notes, "Agenda\n\nWhen do we ship the Android release?\n\nWe ship the Android release on Thursday (00:45).")
        XCTAssertNil(added.changes(notes: notes, segments: segments, speakerLabels: meeting.speakerLabels).answerMessage, "the answer's own text is no change")
        XCTAssertEqual(typed.answerMessage, "Your notes changed after this answer.")
    }

    func testAClosedAnswerDoesNotComeBackWhenThePageOpensAgain() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:45]."])
        let coordinator = makeCoordinator()
        await coordinator.start()
        try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        _ = await waitUntil { coordinator.asks.answers[meeting.id] != nil }

        coordinator.asks.close(meeting.id)
        await coordinator.asks.load(meeting)
        await coordinator.textSaves.finish(meeting.id)

        XCTAssertNil(coordinator.asks.answers[meeting.id])
        let stored = await store.answer(of: meeting.id)
        XCTAssertNil(stored)
    }

    func testASavedAnswerWithNoSentenceGoesWhenThePageOpens() async throws {
        let meeting = try await transcribedMeeting()
        let segments = try await store.savedSegments(of: meeting.id)
        try await store.saveAnswer(savedAnswer(nil, about: meeting, from: segments), for: meeting.id)
        let coordinator = makeCoordinator()
        await coordinator.start()

        await coordinator.asks.load(try XCTUnwrap(coordinator.record(meeting.id)))
        await coordinator.textSaves.finish(meeting.id)

        XCTAssertNil(coordinator.asks.answers[meeting.id], "the model can be wrong that the meeting does not say")
        let stored = await store.answer(of: meeting.id)
        XCTAssertNil(stored)
    }

    func testASavedAnswerThatReadPastTheRecordingsCutGoesWhenThePageOpens() async throws {
        let cut = 40 * MeetingAudioFormat.sampleRate
        let past = try await transcribedMeeting(status: .interrupted)
        let before = try await transcribedMeeting(status: .interrupted)
        for meeting in [past, before] {
            let record = try await store.update(meeting.id) { $0.transcriptEnd = cut }
            let segments = try await store.savedSegments(of: meeting.id)
            let read = meeting.id == past.id ? segments : segments.filter { $0.audioEnd <= cut }
            try await store.saveAnswer(savedAnswer("On Thursday.", about: record, from: read), for: meeting.id)
        }
        let coordinator = makeCoordinator()
        await coordinator.start()

        for meeting in [past, before] {
            await coordinator.asks.load(try XCTUnwrap(coordinator.record(meeting.id)))
        }
        await coordinator.textSaves.finish(past.id)

        XCTAssertNil(coordinator.asks.answers[past.id], "the answer read speech after the cut")
        let stored = await store.answer(of: past.id)
        XCTAssertNil(stored)
        XCTAssertNotNil(coordinator.asks.answers[before.id], "the answer read only lines that end by the cut")
    }

    func testAnAskOnAMacThatCannotRunAModelSaysSo() async throws {
        let meeting = try await transcribedMeeting()
        summaryAvailability = .unavailable
        let coordinator = makeCoordinator()
        await coordinator.start()

        let asked = try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)

        XCTAssertFalse(asked, "the page says why no model answers")
        XCTAssertNil(coordinator.asks.working)
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [])
    }

    func testAskOffersACallAndRecordStartsAMeetingForIt() async throws {
        let coordinator = makeCoordinator()
        await coordinator.start()

        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard
        await coordinator.recordOfferedCall()
        let record = coordinator.live?.record

        XCTAssertEqual(offered, .offer(zoom, event: nil, confirmed: true))
        XCTAssertNil(coordinator.callCard)
        XCTAssertEqual(cardAnswers, ["offer record"])
        XCTAssertEqual(event("meeting_started")?["source"], .label("offer"))
        XCTAssertEqual(record?.title, "Zoom call")
        XCTAssertEqual(record?.callAppBundleID, zoom.bundleID)
        await coordinator.stop()
    }

    func testStopNowEndsAnAutomaticRecordingWhereTheCallEnded() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.audioRetention = .sevenDays }
        await coordinator.start()
        let start = clock
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)

        // Words from 0 to 2.5 s; Zoom releases the microphone at 6.5 s; more
        // words from 6.8 s.
        you.push(tone(2.5, level: 0.3) + silence(4))
        clock += 6.5
        hold([], after: 6.5)
        let card = coordinator.callCard
        you.push(silence(0.3) + tone(2.5, level: 0.5) + silence(0.5))
        clock += 5
        await coordinator.stopEndedCall()
        let segments = try await store.savedSegments(of: id)
        let decoded = await engine.calls
        let keptSamples = try MeetingAudioFileReader.sampleCount(at: store.audioURL(.you, for: id))

        XCTAssertEqual(card, .callEnded(zoom, silent: false, endedAt: start + 6.5, stopsAt: start + 6.5 + 30))
        XCTAssertEqual(decoded, 1, "the words after the call ended leave the audio, so they are never decoded")
        XCTAssertEqual(keptSamples, Int(6.5 * Double(rate)), "the kept audio ends where the call ended")
        XCTAssertEqual(cardAnswers, ["call_ended stop_now"])
        XCTAssertEqual(event("meeting_ended")?["reason"], .label("call_ended"))
        XCTAssertEqual(try XCTUnwrap(coordinator.record(id)?.endedAt).timeIntervalSince(start), 6.5, accuracy: 0.001)
        XCTAssertEqual(segments.map(\.text), [longSentence], "the words after the call ended go")
    }

    func testStopNowWritesEachWordOnceWhenTheCallEndedInsideAPiece() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)

        // One piece with a pause in it. Zoom releases the microphone at 6.5 s.
        you.push(tone(2.5, level: 0.3) + silence(2.5) + tone(2.5, level: 0.3) + silence(0.5))
        clock += 6.5
        hold([], after: 6.5)
        let decoded = await waitUntil { await self.store.readSegments(of: id)?.count == 2 }
        clock += 5
        await coordinator.stopEndedCall()
        let segments = try await store.savedSegments(of: id)

        XCTAssertTrue(decoded, "the piece is decoded during the call, in two parts")
        XCTAssertEqual(segments.map(\.text), [longSentence])
        XCTAssertEqual(segments.map(\.audioEnd), [13 * rate / 2])
    }

    func testARecordingTakesTheEventOfItsCallAndUnlinkGivesTheTitleBack() async throws {
        calendar.access = .granted
        calendar.events = [
            calendarEvent("Design review", in: 10 * 60, link: "https://meet.google.com/abc-defg-hij", people: ["Lena Ortiz"]),
            calendarEvent("Weekly product sync", in: 12 * 60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah", "Arjun Rao"]),
            calendarEvent("Planning", in: 40 * 60, people: ["Kai Moreno"]),
        ]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let read = await waitUntil { coordinator.agenda.upcoming.count == 3 }

        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let id = try XCTUnwrap(coordinator.live?.id)
        let liveTitle = coordinator.live?.record.title
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summarized = coordinator.record(id)
        await coordinator.link(id, to: nil)
        let unlinked = await store.record(id)

        XCTAssertTrue(read)
        XCTAssertTrue(finished)
        XCTAssertEqual(liveTitle, "Weekly product sync", "the event whose link Zoom opens wins over the one that starts sooner")
        XCTAssertEqual(summarized?.title, "Weekly product sync", "the event title wins over the summary's title")
        XCTAssertEqual(summarized?.event?.others.map(\.name), ["Priya Shah", "Arjun Rao"])
        XCTAssertEqual(unlinked?.title, "Zoom call")
        XCTAssertNil(unlinked?.event)
    }

    func testNotesTypedBeforeTheCallStayWithTheRecordingAndJoinOpensTheLink() async throws {
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        let review = calendarEvent("Design review", in: 60 * 60, people: ["Lena Ortiz"])
        calendar.access = .granted
        calendar.events = [sync, review]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()

        try await coordinator.openEvent(sync)
        let planned = try XCTUnwrap(coordinator.openMeetingID)
        _ = await coordinator.notesDrafts.open(planned)
        coordinator.notesDrafts.edit(planned, markdown: "- Release date", base: "", ended: true)
        coordinator.notesDrafts.close(planned)
        await coordinator.unplan(planned)
        try await coordinator.openEvent(review)
        let looked = try XCTUnwrap(coordinator.openMeetingID)
        await coordinator.unplan(looked)
        let keptWhileOpen = coordinator.record(looked) != nil
        coordinator.openMeetingID = nil
        let gone = await waitUntil { coordinator.record(looked) == nil }

        await coordinator.startRecording(for: sync, joins: true)
        let live = coordinator.live?.record
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(planned)?.status == .done }

        XCTAssertTrue(keptWhileOpen, "another section covers the page")
        XCTAssertTrue(gone, "a look at an event page leaves no meeting")
        XCTAssertEqual(openedLinks, [URL(string: "https://us02web.zoom.us/j/8421")!])
        XCTAssertEqual(live?.id, planned, "the recording takes the record of the notes")
        XCTAssertEqual(live?.title, "Weekly product sync")
        XCTAssertTrue(finished)
        XCTAssertEqual(coordinator.meetings.filter { $0.id == planned }.count, 1)
        let notes = try await store.savedNotes(of: planned)
        XCTAssertEqual(notes, "- Release date")
    }

    func testAnEventKeepsItsNotesWhenTheirFirstSaveFails() async throws {
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, people: ["Priya Shah"])
        calendar.access = .granted
        calendar.events = [sync]
        let coordinator = makeCoordinator()
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        try await coordinator.openEvent(sync)
        let opened = try XCTUnwrap(coordinator.openMeetingID)

        try makeReadOnly(opened)
        let planned = try await typeNotes("- Release date", before: sync, in: coordinator)
        let kept = coordinator.record(planned)?.status
        let reopened = await coordinator.notesDrafts.open(planned)
        coordinator.notesDrafts.close(planned)
        try makeWritable(planned)
        await coordinator.prepareForQuit()

        XCTAssertEqual(planned, opened)
        XCTAssertEqual(kept, .planned)
        XCTAssertEqual(reopened, "- Release date", "the page shows them again")
        let notes = try await store.savedNotes(of: planned)
        XCTAssertEqual(notes, "- Release date", "the quit saves them again")
    }

    func testTheEventPageShowsTheOpenItemsAndQuestionsOfTheLastMeetingOfItsSeries() async throws {
        let older = try await transcribedMeeting(daysAgo: 14)
        let newer = try await transcribedMeeting(daysAgo: 7)
        for (meeting, daysAgo) in [(older, 14), (newer, 7)] {
            let past = calendarEvent("Weekly product sync", in: -Double(daysAgo) * 86_400 - 3_600, seriesID: "sync")
            _ = try await store.update(meeting.id) { $0.link(to: past) }
        }
        try await store.saveSummary("## Action items\n- [ ] Send the signup numbers.", for: older.id)
        try await store.saveSummary(
            "## Action items\n- [ ] Review the new onboarding copy before Friday.\n- [x] Book the room.\n\n## Open questions\n- Do we keep the free plan after the launch?",
            for: newer.id
        )
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, seriesID: "sync")
        calendar.access = .granted
        calendar.events = [sync]
        let coordinator = makeCoordinator()
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        try await coordinator.openEvent(sync)
        let plan = try XCTUnwrap(coordinator.openMeetingID)

        let cardMeeting = try XCTUnwrap(coordinator.lastTimeMeeting(for: sync, planID: plan))
        let read = await coordinator.followUpItems(of: cardMeeting.id)
        let card = try XCTUnwrap(MeetingLastTime(record: cardMeeting, items: try XCTUnwrap(read), checkedHere: []))
        let checks = MeetingItemChecks()
        checks.publish(card.rows)
        let review = try XCTUnwrap(card.rows.first)
        checks.toggle(review, done: true, from: .lastTime, meetings: coordinator)
        let tracked = await waitUntil { self.event("meeting_action_item_checked") != nil }
        let saved = try await store.savedSummary(of: newer.id)
        let reread = await coordinator.followUpItems(of: newer.id)
        let afterCheck = MeetingLastTime(record: cardMeeting, items: try XCTUnwrap(reread), checkedHere: checks.checkedHere)
        try await coordinator.moveToTrash(newer.id)
        let afterTrash = coordinator.lastTimeMeeting(for: sync, planID: plan)

        XCTAssertEqual(cardMeeting.id, newer.id, "the card reads the newest meeting of the series")
        XCTAssertEqual(card.rows.map(\.item.text), ["Review the new onboarding copy before Friday."], "a done item is not open")
        XCTAssertEqual(card.questions, ["Do we keep the free plan after the launch?"])
        XCTAssertTrue(tracked)
        XCTAssertEqual(saved?.contains("- [x] Review the new onboarding copy before Friday."), true)
        XCTAssertEqual(afterCheck?.rows.map(\.item.isDone), [true], "the checked row stays, struck through")
        XCTAssertEqual(event("meeting_action_item_checked")?["kind"], .label("last_time"))
        XCTAssertEqual(afterTrash?.id, older.id, "a meeting in the Trash gives the card to the one before it")
    }

    func testAFollowUpLinkChoosesTheMeetingOfTheLastTimeCard() async throws {
        let vendor = try await transcribedMeeting(daysAgo: 8)
        try await store.saveSummary("## Action items\n- [ ] Send the contract to legal.", for: vendor.id)
        let followUp = calendarEvent("Vendor call follow-up", in: 60 * 60, people: ["Lena Ortiz"])
        calendar.access = .granted
        calendar.events = [followUp]
        let coordinator = makeCoordinator()
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let read = await waitUntil { coordinator.agenda.upcoming.count == 1 }
        try await coordinator.openEvent(followUp)
        let plan = try XCTUnwrap(coordinator.openMeetingID)
        let beforeLink = coordinator.lastTimeMeeting(for: followUp, planID: plan)
        try await coordinator.linkFollowUp(plan, to: vendor.id)
        let linked = coordinator.lastTimeMeeting(for: followUp, planID: plan)
        _ = await coordinator.notesDrafts.open(plan)
        coordinator.notesDrafts.close(plan)
        coordinator.openMeetingID = nil
        await coordinator.unplan(plan)
        let keptOnClose = coordinator.record(plan)?.followUpOf

        let relaunched = makeCoordinator()
        await relaunched.start()
        let reread = await waitUntil { relaunched.agenda.upcoming.count == 1 }
        let afterRelaunch = relaunched.lastTimeMeeting(for: followUp, planID: plan)
        try await relaunched.moveToTrash(vendor.id)
        let inTrash = relaunched.lastTimeMeeting(for: followUp, planID: plan)
        try await relaunched.restore(vendor.id)
        let restored = relaunched.lastTimeMeeting(for: followUp, planID: plan)
        try await relaunched.linkFollowUp(plan, to: nil)
        let removed = relaunched.lastTimeMeeting(for: followUp, planID: plan)
        let removedOnDisk = await store.record(plan)
        try await relaunched.linkFollowUp(plan, to: vendor.id)
        await relaunched.unplan(plan)
        let keptAgain = await store.record(plan)?.followUpOf
        calendar.events = []
        calendar.calendarList = []
        await relaunched.agenda.refresh()
        let keptWhileLoading = await store.record(plan)?.followUpOf
        calendar.calendarList = [MeetingCalendarInfo(id: "work", title: "Work", account: "Google", red: 1, green: 0.6, blue: 0)]
        await relaunched.agenda.refresh()
        let expired = await waitUntil { await self.store.record(plan) == nil }

        XCTAssertTrue(read)
        XCTAssertNil(beforeLink, "an event that does not repeat has no last time")
        XCTAssertEqual(linked?.id, vendor.id)
        XCTAssertEqual(keptOnClose, vendor.id, "a linked plan with no notes stays while Coming up shows its event")
        XCTAssertTrue(reread)
        XCTAssertEqual(afterRelaunch?.id, vendor.id)
        XCTAssertNil(inTrash, "a link to a meeting in the Trash counts as no link")
        XCTAssertEqual(restored?.id, vendor.id)
        XCTAssertNil(removed)
        XCTAssertNotNil(removedOnDisk, "Remove Follow-up Link keeps the plan")
        XCTAssertNil(removedOnDisk?.followUpOf)
        XCTAssertEqual(keptAgain, vendor.id)
        XCTAssertEqual(keptWhileLoading, vendor.id, "a read with no calendars is no answer")
        XCTAssertTrue(expired, "the link goes when its event leaves Coming up")
    }

    func testCancelOnAnAutomaticRecordingOfAPlannedEventKeepsTheEventAndItsNotes() async throws {
        let earlier = try await transcribedMeeting(daysAgo: 7)
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        calendar.access = .granted
        calendar.events = [sync]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let planned = try await typeNotes("- Release date", before: sync, in: coordinator)
        try await coordinator.linkFollowUp(planned, to: earlier.id)

        await startAutomatically(coordinator)
        let live = coordinator.live?.id
        let liveLink = coordinator.live?.record.followUpOf
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        let recorded = await waitUntil { !self.store.audioTracks(of: planned).isEmpty }
        guard case .startedAutomatically(zoom, _) = coordinator.callCard else {
            return XCTFail("the recording shows its Cancel card, not \(String(describing: coordinator.callCard))")
        }
        await coordinator.cancelAutomaticRecording()

        XCTAssertEqual(recordingEvents, ["started none", "ended"], "a canceled recording also ends")
        XCTAssertEqual(live, planned, "the recording takes the record of the notes")
        XCTAssertNil(liveLink, "the recording does not take the follow-up link")
        XCTAssertTrue(recorded, "the recording wrote audio before Cancel")
        XCTAssertNil(coordinator.live)
        XCTAssertEqual(coordinator.record(planned)?.status, .planned, "Cancel removes only the recording")
        XCTAssertEqual(coordinator.record(planned)?.title, "Weekly product sync")
        let saved = await store.loadAll().first { $0.id == planned }
        XCTAssertEqual(saved?.status, .planned)
        XCTAssertEqual(saved?.followUpOf, earlier.id, "Cancel gives back the plan with its follow-up link")
        XCTAssertEqual(saved?.tracks, [])
        let notes = try await store.savedNotes(of: planned)
        XCTAssertEqual(notes, "- Release date")
        XCTAssertEqual(store.audioTracks(of: planned), [])
        let segments = await store.readSegments(of: planned)
        XCTAssertEqual(segments, [])
        try await coordinator.openEvent(sync)
        XCTAssertEqual(coordinator.openMeetingID, planned, "the event page opens the same notes")
    }

    func testACancelOfAPlannedEventKeepsOnlyTheFailedNotesSaveForTheQuit() async throws {
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        calendar.access = .granted
        calendar.events = [sync]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let planned = try await typeNotes("- Release date", before: sync, in: coordinator)
        await startAutomatically(coordinator)
        XCTAssertEqual(coordinator.live?.id, planned)

        try makeReadOnly(planned)
        coordinator.textSaves.save(.title, of: planned) {
            try await coordinator.rename(planned, to: "Pricing call")
        }
        _ = await coordinator.notesDrafts.open(planned)
        coordinator.notesDrafts.edit(planned, markdown: "- Release date\n- Ship on Friday", base: "- Release date", ended: true)
        await coordinator.textSaves.finish(planned)
        let titleFailed = coordinator.textSaves.failure(.title, of: planned) != nil
        let notesFailed = coordinator.textSaves.failure(.notes, of: planned) != nil
        try makeWritable(planned)
        await coordinator.cancelAutomaticRecording()
        await coordinator.prepareForQuit()
        let saved = try await recordOnDisk(planned)
        let notes = try await MeetingStore(rootDirectory: root.appendingPathComponent("meetings", isDirectory: true)).savedNotes(of: planned)

        XCTAssertTrue(titleFailed)
        XCTAssertTrue(notesFailed)
        XCTAssertEqual(saved?.status, .planned)
        XCTAssertEqual(saved?.title, "Weekly product sync", "the quit does not give the event the title of the canceled recording")
        XCTAssertEqual(notes, "- Release date\n- Ship on Friday", "the event keeps the notes typed during the recording")
    }

    func testARecordingAfterACancelOfTheSameEventKeepsItsTranscriptPassUntilItsTranscriptIsWritten() async throws {
        let earlier = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 0)
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        calendar.access = .granted
        calendar.events = [sync]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let planned = try await typeNotes("- Release date", before: sync, in: coordinator)
        await engine.close()
        coordinator.finishTranscript(earlier.id)

        await startAutomatically(coordinator)
        await coordinator.cancelAutomaticRecording()
        await coordinator.startRecording(for: sync, joins: false)
        let again = coordinator.live?.id
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        let stopping = Task { await coordinator.stop() }
        let waits = await waitUntil { coordinator.transcriptPasses[planned]?.waiting == true }
        await engine.open()
        let passEnded = await waitUntil { coordinator.transcriptPasses[planned] == nil }
        let segmentsAtPassEnd = try await store.savedSegments(of: planned)
        await stopping.value
        let finished = await waitUntil { coordinator.record(planned)?.status == .done }

        XCTAssertEqual(again, planned, "the new recording takes the planned record again")
        XCTAssertTrue(waits, "the new recording waits for the earlier transcript")
        XCTAssertTrue(passEnded)
        XCTAssertEqual(segmentsAtPassEnd.map(\.text), ["Them speaks here."], "the pass of the new recording ends after its transcript, not with the pass of the canceled one")
        XCTAssertTrue(finished)
    }

    func testAOneOnOneCallNamesTheOtherPersonAndAutomaticPicksTheOneOnOneTemplate() async throws {
        calendar.access = .granted
        calendar.events = [calendarEvent("Catch-up", in: 2 * 60, link: "https://meet.google.com/abc-defg-hij", people: ["Priya Shah"])]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let read = await waitUntil { coordinator.agenda.upcoming.count == 1 }

        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summaryInput = await summaryModel.inputs.joined(separator: "\n")
        let record = try XCTUnwrap(coordinator.record(id))
        let export = MeetingExport.transcript(record: record, segments: try await store.savedSegments(of: id))

        XCTAssertTrue(read)
        XCTAssertTrue(finished)
        XCTAssertEqual(record.templateID, MeetingTemplate.automaticID, "the meeting keeps Automatic, so a later link can change the pick")
        XCTAssertTrue(summaryInput.contains(MeetingTemplate.oneOnOne.sections), "Automatic picks 1:1 for an event with one other person")
        XCTAssertTrue(summaryInput.contains("Priya: Them speaks here."))
        XCTAssertTrue(summaryInput.contains("\"Priya\" is the other person on the call."))
        XCTAssertTrue(export.contains("Priya: Them speaks here."))
        XCTAssertTrue(export.contains("You: "))
    }

    func testTheReminderJoinsAndRecordsAndDuringARecordingStopsItFirst() async throws {
        let sync = calendarEvent("Weekly product sync", in: 50, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        let review = calendarEvent("Design review", in: 55, link: "https://teams.microsoft.com/l/meetup-join/19", people: ["Lena Ortiz"])
        let lunch = calendarEvent("Lunch", in: 40)
        calendar.access = .granted
        calendar.events = [sync, review, lunch]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let reminded = await waitUntil { coordinator.callCard == .reminder(sync) }

        await coordinator.recordReminder(joins: true)
        let first = try XCTUnwrap(coordinator.live?.record)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        calendar.change()
        let remindedDuring = await waitUntil { coordinator.callCard == .reminder(review) && coordinator.live?.id == first.id }
        await coordinator.recordReminder(joins: true)
        let second = coordinator.live?.record
        let firstFinished = await waitUntil { coordinator.record(first.id)?.status == .done }
        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        let followed = await waitUntil { coordinator.live?.record.callAppBundleID == teams.bundleID }
        let cardForTheEventCall = coordinator.callCard

        XCTAssertTrue(reminded, "Lunch has no people and no call link, so it gets no reminder")
        XCTAssertEqual(first.event?.id, sync.id)
        XCTAssertTrue(remindedDuring, "the next reminder shows during the recording")
        XCTAssertEqual(second?.event?.id, review.id)
        XCTAssertNotEqual(second?.id, first.id)
        XCTAssertTrue(firstFinished, "the stopped recording gets its transcript and summary")
        XCTAssertTrue(followed, "the recording of the event follows the event's Teams call, not the Zoom call that goes on")
        XCTAssertNil(cardForTheEventCall, "the event's own call does not ask to stop its recording")
        XCTAssertEqual(openedLinks.map(\.host), ["us02web.zoom.us", "teams.microsoft.com"])
    }

    func testACallNearTheEndOfAMeetingLinksToTheMeetingThatRuns() async throws {
        let planning = calendarEvent("Planning", in: -50 * 60, minutes: 60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        let standup = calendarEvent("Standup", in: 10 * 60, link: "https://us02web.zoom.us/j/9137", people: ["Lena Ortiz"])

        let event = try await automaticRecordingEvent(with: [planning, standup])

        XCTAssertEqual(event, planning.id, "the meeting that runs wins over the next one")
    }

    func testAnEarlyCallLinksToTheNextMeetingWhoseLinkTheCallAppRuns() async throws {
        let planning = calendarEvent("Planning", in: -2 * 60, minutes: 60, people: ["Priya Shah"])
        let review = calendarEvent("Design review", in: 8 * 60, link: "https://us02web.zoom.us/j/9137", people: ["Lena Ortiz"])

        let event = try await automaticRecordingEvent(with: [planning, review])

        XCTAssertEqual(event, review.id, "the call link wins over the meeting that runs")
    }

    func testAnEarlyCallLinksToTheNextMeetingOverAFocusBlockThatRuns() async throws {
        let focus = calendarEvent("Focus time", in: -60, minutes: 60)
        let sync = calendarEvent("Sync with Bob", in: 3 * 60, people: ["Bob Lee"])

        let event = try await automaticRecordingEvent(with: [focus, sync])

        XCTAssertEqual(event, sync.id, "a meeting wins over an event with no other people and no call link")
    }

    /// The event of the recording that Record Automatically starts for a
    /// Zoom call now.
    private func automaticRecordingEvent(with events: [MeetingEvent]) async throws -> MeetingEventID? {
        calendar.access = .granted
        calendar.events = events
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let read = await waitUntil { coordinator.agenda.upcoming.count == events.count }
        XCTAssertTrue(read)
        await startAutomatically(coordinator)
        let event = try XCTUnwrap(coordinator.live?.record).event?.id
        await coordinator.stop()
        return event
    }

    func testANewCallDuringARecordingOffersItsEventAndStopAndRecordSwitches() async throws {
        let sync = calendarEvent("Weekly product sync", in: -60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        let review = calendarEvent("Design review", in: 3 * 60, link: "https://teams.microsoft.com/l/meetup-join/19", people: ["Lena Ortiz"])
        calendar.access = .granted
        calendar.events = [sync, review]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 2 }
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard
        await coordinator.recordOfferedCall()
        let first = try XCTUnwrap(coordinator.live?.record)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        coordinator.updateSettings { $0.callStartAction = .recordAutomatically }

        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        let offeredDuring = coordinator.callCard
        coordinator.declineOffer()
        let keptID = coordinator.live?.id
        hold(holding(zoom), after: 1)
        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        await coordinator.recordOfferedCall()
        let second = coordinator.live?.record
        let firstFinished = await waitUntil { coordinator.record(first.id)?.status == .done }
        coordinator.updateSettings { $0.callStartAction = .doNothing }
        hold(holding(zoom, teams, faceTime), after: 1)
        hold(holding(zoom, teams, faceTime), after: 2)
        let cardWithDoNothing = coordinator.callCard

        XCTAssertEqual(offered, .offer(zoom, event: sync, confirmed: true), "the offer names the event whose call runs")
        XCTAssertEqual(first.event?.id, sync.id)
        XCTAssertEqual(offeredDuring, .offer(teams, event: review, confirmed: true), "a new call during a recording asks, also with Record Automatically, and names its own event")
        XCTAssertEqual(keptID, first.id, "Keep Recording leaves the recording alone")
        XCTAssertEqual(second?.event?.id, review.id)
        XCTAssertEqual(second?.callAppBundleID, teams.bundleID)
        XCTAssertNotEqual(second?.id, first.id)
        XCTAssertTrue(firstFinished, "the stopped recording gets its transcript and summary")
        XCTAssertEqual(cardAnswers, ["offer record", "offer keep_recording", "offer record"])
        XCTAssertNil(cardWithDoNothing, "Do Nothing asks nothing")
        XCTAssertEqual(coordinator.live?.id, second?.id)
        XCTAssertEqual(host.startErrors, [])
        await coordinator.stop()
    }

    func testAnOfferKeepsTheRemindersOfItsEventAndStopAndRecordLinksOnlyTheEventOfTheCard() async throws {
        let sync = calendarEvent("Weekly product sync", in: 4 * 60, link: "https://us02web.zoom.us/j/8421", people: ["Priya Shah"])
        calendar.access = .granted
        calendar.events = [sync]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 1 }
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard
        coordinator.declineOffer()

        clock += 3 * 60 + 10
        calendar.change()
        let reminded = await waitUntil { coordinator.callCard == .reminder(sync) }
        await coordinator.recordReminder(joins: false)
        let first = try XCTUnwrap(coordinator.live?.record)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        let followedZoom = await waitUntil { coordinator.live?.record.callAppBundleID == zoom.bundleID }
        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        let offeredDuring = coordinator.callCard
        await coordinator.recordOfferedCall()
        let second = coordinator.live?.record
        let firstFinished = await waitUntil { coordinator.record(first.id)?.status == .done }

        XCTAssertEqual(offered, .offer(zoom, event: sync, confirmed: true))
        XCTAssertTrue(reminded, "Not Now on the offer keeps the reminder of its event")
        XCTAssertEqual(first.event?.id, sync.id)
        XCTAssertTrue(followedZoom, "the recording of the event follows its Zoom call that goes on")
        XCTAssertEqual(offeredDuring, .offer(teams, event: nil, confirmed: true), "the event that records is not the event of the new call")
        XCTAssertNil(second?.event, "Stop and Record links only the event that the card names")
        XCTAssertEqual(second?.title, "Microsoft Teams call")
        XCTAssertTrue(firstFinished)
        await coordinator.stop()
    }

    func testACallThatWaitedAsksWhenTheRecordingAfterAStopCannotStart() async throws {
        let review = calendarEvent("Design review", in: 50, people: ["Lena Ortiz"])
        calendar.access = .granted
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let first = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        calendar.events = [review]
        calendar.change()
        let reminded = await waitUntil { coordinator.callCard == .reminder(review) }

        hold([], after: 1)
        hold(holding(faceTime), after: 1)
        hold(holding(faceTime), after: 2)
        you.failsToStart = true
        them.failsToStart = true
        await coordinator.recordReminder(joins: false)
        let card = coordinator.callCard
        let firstFinished = await waitUntil { coordinator.record(first)?.status == .done }

        XCTAssertTrue(reminded)
        XCTAssertNil(coordinator.live)
        XCTAssertEqual(host.startErrors.count, 1)
        XCTAssertTrue(firstFinished, "the stopped recording gets its transcript and summary")
        guard case .offer(faceTime, _, _) = card else {
            return XCTFail("the call that waited for the stop asks when nothing records, not \(String(describing: card))")
        }
    }

    func testAReminderWaitsWhileACardThatRanksHigherShows() async throws {
        speechlessLimit = 10
        cardDurations.stop = 60
        calendar.access = .granted
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        try await coordinator.startMeeting(source: .manual)
        you.push(silence(10))
        them.push(silence(10))
        let warned = await waitUntil { coordinator.callCard != nil }

        let review = calendarEvent("Design review", in: 50, people: ["Lena Ortiz"])
        calendar.events = [review]
        calendar.change()
        let read = await waitUntil { coordinator.agenda.upcoming.count == 1 }
        let cardWhileWarned = coordinator.callCard
        coordinator.keepRecording()
        let cardAfterAnswer = coordinator.callCard
        calendar.events = []
        calendar.change()
        let gone = await waitUntil { coordinator.callCard == nil }

        XCTAssertTrue(warned)
        XCTAssertTrue(read)
        guard case .noSpeech = cardWhileWarned else {
            return XCTFail("the reminder waits while the no-speech card shows, not \(String(describing: cardWhileWarned))")
        }
        XCTAssertEqual(cardAfterAnswer, .reminder(review), "the reminder shows when the card before it closes")
        XCTAssertTrue(gone, "the reminder goes when its event leaves the calendar")
        await coordinator.stop()
    }

    func testACardWarnsBeforeTheNoSpeechStopAndKeepRecordingCountsAgain() async throws {
        speechlessLimit = 10
        cardDurations.stop = 0.5
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let start = clock

        you.push(silence(10))
        them.push(silence(10))
        let warned = await waitUntil { coordinator.callCard != nil }
        let firstCard = coordinator.callCard
        coordinator.keepRecording()
        try await Task.sleep(for: .milliseconds(100))
        let keptRecording = coordinator.live != nil && coordinator.callCard == nil
        clock += 10
        you.push(silence(10))
        them.push(silence(10))
        let warnedAgain = await waitUntil { coordinator.callCard != nil }
        let secondCard = coordinator.callCard
        let stopped = await waitUntil { coordinator.live == nil }

        XCTAssertTrue(warned)
        XCTAssertEqual(firstCard, .noSpeech(after: 10, stopsAt: start + 0.5))
        XCTAssertTrue(keptRecording, "Keep Recording counts the time with no speech again from then")
        XCTAssertTrue(warnedAgain)
        XCTAssertEqual(secondCard, .noSpeech(after: 10, stopsAt: start + 10.5), "the count starts again at Keep Recording")
        XCTAssertTrue(stopped, "with no answer, the recording stops when the card's time is over")
        XCTAssertEqual(cardAnswers, ["no_speech keep_recording", "no_speech timeout"])
        XCTAssertEqual(event("meeting_ended")?["reason"], .label("no_speech"))
    }

    func testTheCallEndedCardComesBackAfterTheNoSpeechCard() async throws {
        speechlessLimit = 10
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        hold([], after: 1)
        let callEnded = coordinator.callCard

        you.push(silence(10))
        them.push(silence(10))
        let warned = await waitUntil { if case .noSpeech = coordinator.callCard { true } else { false } }
        coordinator.keepRecording()
        let cardAfterTheAnswer = coordinator.callCard

        guard case .callEnded(zoom, silent: false, _, stopsAt: nil) = callEnded else {
            return XCTFail("a recording that the user started asks at the call end, not \(String(describing: callEnded))")
        }
        XCTAssertTrue(warned, "the no-speech card shows over the call-ended card")
        XCTAssertEqual(cardAfterTheAnswer, callEnded, "the call-ended question comes back")
        XCTAssertEqual(cardAnswers, ["offer record", "no_speech keep_recording"])
        await coordinator.stop()
    }

    func testMoveToTrashHidesTheMeetingEverywhereAndRestoreBringsItBack() async throws {
        let trashed = try await transcribedMeeting()
        let kept = try await transcribedMeeting()
        let segments = try await store.savedSegments(of: trashed.id)
        try await store.saveAnswer(savedAnswer("On Thursday.", about: trashed, from: segments), for: trashed.id)
        let coordinator = makeCoordinator()
        await coordinator.start()
        let words: Set<String> = ["android", "release"]
        func indexed(_ id: UUID) async -> Bool {
            (try? await coordinator.index.candidates(question: words, searchWords: [], in: [id: 0]).isEmpty == false) ?? false
        }
        let indexedAtLaunch = await waitUntil { await indexed(trashed.id) }

        // Notes that the disk refuses keep the meeting where it is.
        let notesFile = store.folder(for: trashed.id).appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: notesFile, withIntermediateDirectories: false)
        coordinator.notesDrafts.edit(trashed.id, markdown: "Ask legal.", base: "", ended: true)
        var refused: MeetingTrashError?
        do {
            try await coordinator.moveToTrash(trashed.id)
        } catch let error as MeetingTrashError {
            refused = error
        }
        let stayed = coordinator.record(trashed.id) != nil

        try FileManager.default.removeItem(at: notesFile)
        try await coordinator.moveToTrash(trashed.id)
        let notesSaved = try await store.savedNotes(of: trashed.id)
        let unindexed = await waitUntil { await !indexed(trashed.id) }
        let hidden = (
            meetings: coordinator.meetings.map(\.id),
            recorded: coordinator.recordedMeetings.map(\.id),
            library: coordinator.libraryMeetings.map(\.id),
            trash: coordinator.trashed.map(\.id)
        )

        try await coordinator.restore(trashed.id)
        let reindexed = await waitUntil { await indexed(trashed.id) }
        await coordinator.asks.load(try XCTUnwrap(coordinator.record(trashed.id)))

        XCTAssertTrue(indexedAtLaunch)
        guard case .unsaved(.notes, _) = refused else { return XCTFail("the notes are not saved, not \(String(describing: refused))") }
        XCTAssertTrue(stayed)
        XCTAssertEqual(notesSaved, "Ask legal.", "the move retries the failed save first")
        XCTAssertTrue(unindexed)
        XCTAssertEqual(hidden.meetings, [kept.id])
        XCTAssertEqual(hidden.recorded, [kept.id], "the command line lists recorded meetings")
        XCTAssertEqual(hidden.library, [kept.id], "Ask your meetings reads the library")
        XCTAssertEqual(hidden.trash, [trashed.id])
        XCTAssertEqual(Set(coordinator.meetings.map(\.id)), [trashed.id, kept.id])
        XCTAssertTrue(coordinator.trashed.isEmpty)
        XCTAssertTrue(reindexed)
        XCTAssertNotNil(coordinator.asks.answers[trashed.id], "the saved answer loads again")
    }

    func testTheTrashDeletesAMeetingThirtyDaysAfterItsMove() async throws {
        // A time whose milliseconds read back from the file 1 ms less.
        clock += 0.857
        let meeting = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let folder = store.folder(for: meeting.id)
        try await coordinator.moveToTrash(meeting.id)
        let shownAtTheFirstMove = coordinator.trashed

        // Undo, and a move a day later; Empty Trash answers the first list.
        try await coordinator.restore(meeting.id)
        clock += 24 * 3_600
        try await coordinator.moveToTrash(meeting.id)
        try await coordinator.emptyTrash(shownAtTheFirstMove)
        let keptByTheOldList = FileManager.default.fileExists(atPath: folder.path)

        clock += 30 * 24 * 3_600 - 3_600
        await coordinator.agenda.refresh()
        let keptAtTheLastHour = FileManager.default.fileExists(atPath: folder.path)
        let trashedAt = try XCTUnwrap(coordinator.trashed.first?.trashedAt)
        let daysLeft = MeetingCoordinator.trashDaysLeft(after: trashedAt, now: clock)

        clock += 3_600
        await coordinator.agenda.refresh()

        XCTAssertTrue(keptByTheOldList, "the meeting went back to the Trash after the list was shown")
        XCTAssertTrue(keptAtTheLastHour, "29 days and 23 hours after the move, the meeting stays")
        XCTAssertEqual(daysLeft, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(coordinator.trashed.isEmpty)
        XCTAssertEqual(analytics.trackedEvents.map(\.name).filter { $0.hasPrefix("meeting_moved") || $0.hasPrefix("meeting_restored") }, ["meeting_moved_to_trash", "meeting_restored", "meeting_moved_to_trash"])
    }

    func testAFewWordsCardAsksAfterTheTranscriptUnlessTheMeetingHasNotes() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let withNotes = try XCTUnwrap(coordinator.live?.id)
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        try await store.saveNotes("Ask legal.", for: withNotes)
        await coordinator.stop()
        let cardWithNotes = coordinator.callCard

        try await coordinator.startMeeting(source: .manual)
        let fewWords = try XCTUnwrap(coordinator.live?.id)
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        clock += 120
        await coordinator.stop()
        let asked = await waitUntil { coordinator.callCard != nil }
        let card = coordinator.callCard
        try await coordinator.trashMeetingWithFewWords(fewWords)

        XCTAssertNil(cardWithNotes, "notes make a meeting worth keeping")
        XCTAssertTrue(asked)
        XCTAssertEqual(card, .fewWords(meetingID: fewWords, title: "Meeting", recorded: 120), "3 words: \"Them speaks here.\"")
        XCTAssertNil(coordinator.record(fewWords))
        XCTAssertEqual(coordinator.trashed.map(\.id), [fewWords])
        XCTAssertNil(coordinator.callCard)
        XCTAssertEqual(cardAnswers, ["few_words delete_meeting"])
    }

    func testACallThatStartsAfterTheRecordedCallEndedWaitsForTheStop() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let first = try XCTUnwrap(coordinator.live?.id)

        hold([], after: 1)
        hold(holding(faceTime), after: 1)
        hold(holding(faceTime, teams), after: 1)
        hold(holding(faceTime, teams), after: 2)
        let cardWhileRecording = coordinator.callCard
        await coordinator.stopEndedCall()
        let started = await waitUntil { coordinator.live.map { $0.id != first } ?? false }
        try await Task.sleep(for: .milliseconds(100))

        guard case .callEnded(zoom, silent: false, _, _) = cardWhileRecording else {
            return XCTFail("the call-ended card stays while the new call waits, not \(String(describing: cardWhileRecording))")
        }
        XCTAssertTrue(started, "the new call records on its own after the first recording stops")
        XCTAssertEqual(coordinator.live?.record.callAppBundleID, teams.bundleID, "of two calls that waited, the newest records")
        XCTAssertEqual(host.startErrors, [])
        XCTAssertEqual(coordinator.record(first)?.callAppBundleID, zoom.bundleID)
        await coordinator.stop()
    }

    func testTheRecordingStopsAtFourHoursWithItsTranscriptAndTheCallThatWaitedRecords() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        await startAutomatically(coordinator)
        let first = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        hold([], after: 1)
        hold(holding(faceTime), after: 1)
        hold(holding(faceTime), after: 2)

        clock += 4 * 60 * 60 - 1
        try await Task.sleep(for: .milliseconds(100))
        let recordsBeforeTheLimit = coordinator.live?.id == first
        clock += 1
        let started = await waitUntil { coordinator.live.map { $0.id != first } ?? false }
        let finished = await waitUntil { coordinator.record(first)?.status == .done }

        XCTAssertTrue(recordsBeforeTheLimit, "the recording goes on until four hours")
        XCTAssertTrue(started, "the call that waited records after the stop")
        XCTAssertEqual(coordinator.live?.record.callAppBundleID, faceTime.bundleID)
        XCTAssertTrue(finished)
        XCTAssertEqual(notices.filter { $0 == .stoppedAtTimeLimit(first, after: 4 * 60 * 60) }.count, 1)
        let segments = try await store.savedSegments(of: first)
        XCTAssertEqual(segments.map(\.text), [longSentence], "the stopped recording keeps its transcript")
        XCTAssertEqual(analytics.trackedEvents.first { $0.name == "meeting_ended" }?.props["reason"], .label("time_limit"))
        await coordinator.stop()
    }

    func testSleepStopsTheRecordingAndTheWakeShowsItAndRecordsTheCallThatWaited() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        hold([], after: 1)
        hold(holding(faceTime), after: 1)
        hold(holding(faceTime), after: 2)
        let cardBeforeSleep = coordinator.callCard

        await coordinator.systemWillSleep()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        try await Task.sleep(for: .milliseconds(200))
        let cardAfterSleep = coordinator.callCard
        let recordsAfterSleep = coordinator.live != nil
        let noticesAtSleep = sleepNotices(notices)
        hold(holding(faceTime), after: 60)
        coordinator.systemDidWake()
        let faceTimeRecords = await waitUntil { coordinator.live?.record.callAppBundleID == faceTime.bundleID }

        guard case .callEnded(zoom, silent: false, _, stopsAt: .some) = cardBeforeSleep else {
            return XCTFail("the recording counts down after Zoom left, not \(String(describing: cardBeforeSleep))")
        }
        XCTAssertTrue(finished, "the recording that sleep stopped gets its transcript and summary")
        let segments = try await store.savedSegments(of: id)
        XCTAssertEqual(segments.map(\.text), [longSentence])
        XCTAssertNil(cardAfterSleep, "sleep closes the countdown and shows no card")
        XCTAssertFalse(recordsAfterSleep, "the FaceTime call that waited does not record before the wake")
        XCTAssertEqual(noticesAtSleep, [], "the notice waits for the wake")
        XCTAssertTrue(faceTimeRecords, "after the wake the call that waited records")
        XCTAssertEqual(sleepNotices(notices), [id], "the wake says that the sleep stopped the recording")
        XCTAssertEqual(analytics.trackedEvents.first { $0.name == "meeting_ended" }?.props["reason"], .label("sleep"))
        await coordinator.stop()
    }

    func testACallThatHoldsTheMicrophoneThroughASleepAsksAfterTheWake() async throws {
        try await assertTheCallAfterAWake(.ask, letsGoAtTheSleep: false)
    }

    func testACallThatTakesTheMicrophoneAgainAfterAWakeAsksOnce() async throws {
        try await assertTheCallAfterAWake(.ask, letsGoAtTheSleep: true)
    }

    func testACallThatHoldsTheMicrophoneThroughASleepRecordsAutomaticallyAfterTheWake() async throws {
        try await assertTheCallAfterAWake(.recordAutomatically, letsGoAtTheSleep: false)
    }

    func testACallThatTakesTheMicrophoneAgainAfterAWakeRecordsAutomaticallyOnce() async throws {
        try await assertTheCallAfterAWake(.recordAutomatically, letsGoAtTheSleep: true)
    }

    func testACallWhoseOfferTheUserClosedGetsNoCardAfterTheWake() async throws {
        let coordinator = makeCoordinator()
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let offered = await waitUntil { if case .offer(zoom, _, _) = coordinator.callCard { true } else { false } }
        coordinator.declineOffer()

        await coordinator.systemWillSleep()
        uptime += 60
        let read = await wakeAndRead(coordinator)
        hold(holding(zoom), after: 2)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertTrue(offered)
        XCTAssertTrue(read)
        XCTAssertNil(coordinator.callCard, "Not Now holds across the sleep")
        XCTAssertNil(coordinator.live)
    }

    func testARecordingThatTheUserStoppedBeforeTheSleepGivesNothingAfterTheWake() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }

        await coordinator.systemWillSleep()
        uptime += 60
        let read = await wakeAndRead(coordinator)
        hold(holding(zoom), after: 2)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertTrue(finished)
        XCTAssertTrue(read)
        XCTAssertNil(coordinator.callCard, "the user stopped the recording of this call")
        XCTAssertNil(coordinator.live)
        XCTAssertEqual(sleepNotices(notices), [])
    }

    func testAWakeOnTheLockScreenWaitsForTheUnlock() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        await startAutomatically(coordinator)
        let first = try XCTUnwrap(coordinator.live?.id)

        await coordinator.systemWillSleep()
        screenLocked = true
        hold([], after: 1)
        coordinator.systemDidWake()
        hold(holding(zoom), after: 60)
        hold(holding(zoom), after: 2)
        hold(holding(faceTime, zoom), after: 2)
        try await Task.sleep(for: .milliseconds(200))
        let recordsOnTheLockScreen = coordinator.live != nil
        let noticesOnTheLockScreen = sleepNotices(notices)
        screenLocked = false
        let recordsAfterTheUnlock = await waitUntil { coordinator.live.map { $0.id != first } ?? false }

        XCTAssertFalse(recordsOnTheLockScreen, "no call records on the lock screen: Zoom took the microphone again, and FaceTime is new")
        XCTAssertEqual(noticesOnTheLockScreen, [])
        XCTAssertTrue(recordsAfterTheUnlock)
        XCTAssertEqual(sleepNotices(notices), [first])
        await coordinator.stop()
    }

    func testARejoinOfferAtTheSleepRecordsTheCallAfterTheUnlock() async throws {
        cardDurations.stop = 0.3
        cardDurations.offer = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard

        await coordinator.systemWillSleep()
        let cardAtTheSleep = coordinator.callCard
        screenLocked = true
        coordinator.systemDidWake()
        try await Task.sleep(for: .milliseconds(600))
        let recordsOnTheLockScreen = coordinator.live != nil
        screenLocked = false
        let recordsAfterTheUnlock = await waitUntil { coordinator.live.map { $0.id != id } ?? false }

        XCTAssertTrue(summarized)
        XCTAssertEqual(offered, .offer(zoom, event: nil, confirmed: true), "Record Automatically asks about the rejoin")
        XCTAssertNil(cardAtTheSleep, "the offer closes at the sleep")
        XCTAssertFalse(recordsOnTheLockScreen)
        XCTAssertTrue(recordsAfterTheUnlock, "the call that the offer asked about records after the unlock, as a new meeting")
        XCTAssertEqual(coordinator.meetings.count, 2)
        guard case .startedAutomatically(zoom, _) = coordinator.callCard else {
            return XCTFail("the new recording shows its Cancel card, not the offer again")
        }
        await coordinator.stop()
    }

    func testAnOfferDuringARecordingThatFollowsNoCallAsksAgainAfterTheWake() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        let review = calendarEvent("Design review", in: 0, link: "https://meet.google.com/abc-defg-hij")
        try await coordinator.startMeeting(source: .manual, event: review)
        let first = try XCTUnwrap(coordinator.live?.id)
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard

        await coordinator.systemWillSleep()
        let cardAtTheSleep = coordinator.callCard
        uptime += 60
        let read = await wakeAndRead(coordinator)
        let asksAgain = await waitUntil { coordinator.callCard?.offeredCall == zoom }

        XCTAssertEqual(offered?.offeredCall, zoom, "the recording of the Google Meet event asks about the Zoom call")
        XCTAssertNil(cardAtTheSleep?.offeredCall, "the offer closes at the sleep")
        XCTAssertTrue(read)
        XCTAssertTrue(asksAgain, "the Zoom call asks again after the wake")
        XCTAssertNil(coordinator.live)
        XCTAssertEqual(coordinator.meetings.map(\.id), [first])
    }

    func testARejoinStartThatASleepForgetsRecordsANewMeetingAfterAWakeWithNoPassword() async throws {
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard
        host.holdsAccess = true
        let record = Task { await coordinator.recordOfferedCall() }
        let startWaits = await waitUntil { host.waitsForAccess }

        await coordinator.systemWillSleep()
        let read = await wakeAndRead(coordinator)
        host.answerAccess(true)
        await record.value

        XCTAssertTrue(summarized)
        XCTAssertEqual(offered, .offer(zoom, event: nil, confirmed: true), "Record Automatically asks about the rejoin")
        XCTAssertTrue(startWaits)
        XCTAssertTrue(read)
        XCTAssertNotEqual(coordinator.live?.id, nil, "the call records after the sleep forgot the meeting")
        XCTAssertNotEqual(coordinator.live?.id, id, "a new meeting")
        XCTAssertEqual(coordinator.meetings.count, 2)
        XCTAssertEqual(host.startErrors, [], "no alert")
        await coordinator.stop()
    }

    func testAnAutomaticStartThatTheSleepStopsRecordsTheCallAfterTheUnlock() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.chooseCallStartAction(.recordAutomatically)
        host.holdsAccess = true
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let startWaits = await waitUntil { host.waitsForAccess }

        await coordinator.systemWillSleep()
        host.answerAccess(true)
        screenLocked = true
        coordinator.systemDidWake()
        hold(holding(zoom), after: 60)
        try await Task.sleep(for: .milliseconds(200))
        let recordsOnTheLockScreen = coordinator.live != nil
        screenLocked = false
        let recordsAfterTheUnlock = await waitUntil { coordinator.live?.record.callAppBundleID == zoom.bundleID }

        XCTAssertTrue(startWaits)
        XCTAssertFalse(recordsOnTheLockScreen, "the sleep stops the start")
        XCTAssertTrue(recordsAfterTheUnlock, "the call gets its recording after the unlock")
        XCTAssertEqual(coordinator.meetings.count, 1)
        XCTAssertEqual(host.startErrors, [], "no alert")
        await coordinator.stop()
    }

    func testARecordingThatIsPausedAtTheSleepStartsNoRecordingAfterTheWake() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        await coordinator.pause()

        await coordinator.systemWillSleep()
        uptime += 60
        let read = await wakeAndRead(coordinator)
        hold(holding(zoom), after: 2)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertTrue(read)
        XCTAssertNil(coordinator.live, "the user paused for this talk")
        XCTAssertEqual(coordinator.meetings.count, 1)
        XCTAssertEqual(sleepNotices(notices), [id], "the notice still shows")
    }

    func testASecondSleepBeforeTheUnlockShowsTheNoticeOnceAtTheNextUnlock() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let id = try XCTUnwrap(coordinator.live?.id)

        await coordinator.systemWillSleep()
        screenLocked = true
        coordinator.systemDidWake()
        try await Task.sleep(for: .milliseconds(100))
        await coordinator.systemWillSleep()
        screenLocked = false
        uptime += 60
        try await Task.sleep(for: .milliseconds(100))
        let noticesWhileAsleep = sleepNotices(notices)
        let cardWhileAsleep = coordinator.callCard
        screenLocked = true
        coordinator.systemDidWake()
        try await Task.sleep(for: .milliseconds(100))
        let noticesBeforeTheUnlock = sleepNotices(notices)
        screenLocked = false
        let asked = await waitUntil { if case .offer(zoom, _, _) = coordinator.callCard { true } else { false } }
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(noticesWhileAsleep, [], "the second sleep ends the wait of the first wake")
        XCTAssertNil(cardWhileAsleep?.offeredCall)
        XCTAssertEqual(noticesBeforeTheUnlock, [])
        XCTAssertTrue(asked, "the call that goes on asks at the unlock")
        XCTAssertEqual(sleepNotices(notices), [id], "one notice")
    }

    func testNoSoundFromTheCallForTwoMinutesWarnsAndSoundEndsTheWarning() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let session = try XCTUnwrap(coordinator.live)

        // The two minutes count from its first audio.
        let started = await waitUntil { them.startCount == 1 && !them.isStarting }
        uptime += 30
        them.push(silence(1))
        uptime += 119
        try await Task.sleep(for: .milliseconds(1200))
        let problemBeforeTheLimit = session.callAudioProblem
        uptime += 1
        let warned = await waitUntil { session.callAudioProblem != nil }
        let problem = session.callAudioProblem
        them.push(tone(1, level: 0.3))
        let cleared = await waitUntil { session.callAudioProblem == nil }

        XCTAssertTrue(started)
        XCTAssertNil(problemBeforeTheLimit)
        XCTAssertTrue(warned)
        XCTAssertEqual(problem, .neverHeard)
        XCTAssertEqual(notices, [.callAudioNeverHeard])
        XCTAssertTrue(cleared, "call sound ends the warning")
        await coordinator.stop()
    }

    func testRestartCallAudioStartsTheCallTrackAgainAfterItsSoundStopped() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let session = try XCTUnwrap(coordinator.live)
        let id = session.id
        uptime += 5
        them.push(tone(2.5, level: 0.5) + silence(0.5))

        uptime += 120
        let warned = await waitUntil { session.callAudioProblem != nil }
        let problem = session.callAudioProblem
        coordinator.restartCallAudio()
        let startedAgain = await waitUntil { them.startCount == 2 && !them.isStarting }
        them.push(silence(1))
        let warningGone = await waitUntil { session.callAudioProblem == nil }
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .noSpeech }

        XCTAssertTrue(warned)
        XCTAssertEqual(problem, .stopped(since: 5))
        XCTAssertEqual(notices.first, .callAudioStopped)
        XCTAssertTrue(startedAgain)
        XCTAssertTrue(warningGone)
        XCTAssertEqual(them.stopCount, 2, "the restart and the stop")
        XCTAssertEqual(them.startCount, 2, "the start and the restart")
        XCTAssertTrue(finished, "three words get no summary")
        let segments = try await store.savedSegments(of: id)
        XCTAssertEqual(segments.map(\.text), ["Them speaks here."])
    }

    func testARecordingStartsAndStopsWhileMacOSAsksAboutSystemAudio() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        let answer = askAboutSystemAudio()
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        let asks = await waitUntil { them.isStarting }

        you.push(tone(2.5, level: 0.3) + silence(5.5))
        let shown = await waitUntil { session.transcript.lines.map(\.text) == [longSentence] }
        await coordinator.stop()
        let asksAfterTheStop = them.isStarting
        answer.signal()
        let ended = await waitUntil { them.stopCount == 1 }
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(asks, "the recording runs while the start of the call track waits")
        XCTAssertTrue(shown, "the lines of the user do not wait for the answer")
        XCTAssertTrue(asksAfterTheStop, "the stop does not wait for the answer")
        XCTAssertTrue(ended, "a start that ends after the stop stops the call track")
        XCTAssertEqual(them.startCount, 1)
        XCTAssertEqual(final.map(\.text), [longSentence])
    }

    func testTheCallTrackRecordsAfterALateAnswerToMacOSAlsoAcrossAPause() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        let answer = askAboutSystemAudio()
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        let asks = await waitUntil { them.isStarting }
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        uptime += 3
        await coordinator.pause()
        uptime += 60
        try await coordinator.resume()
        let asksAfterTheResume = them.isStarting

        uptime += 96
        answer.signal()
        let answered = await waitUntil { !them.isStarting }
        uptime += 8
        them.push(tone(2.5, level: 0.5) + silence(5.5))
        you.push(silence(14))
        let shown = await waitUntil { session.transcript.lines.map(\.track) == [.you, .them] }
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(asks)
        XCTAssertTrue(asksAfterTheResume, "neither the pause nor the resume waits for the answer")
        XCTAssertTrue(answered)
        XCTAssertTrue(shown)
        XCTAssertEqual(them.startCount, 1)
        XCTAssertEqual(them.stopCount, 1, "only the end of the recording stops the call track")
        XCTAssertEqual(final.map(\.track), [.you, .them])
        XCTAssertEqual(final.map(\.audioStart), [0, 99 * rate], "silence fills the time before the answer")
    }

    func testTheFirstWordsAfterAPauseShowWhileTheMeetingRecords() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        // The two tracks never end at the same sample.
        push(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(2.9))
        uptime += 3
        await coordinator.pause()
        let shownInThePause = await waitUntil { session.transcript.lines.map(\.track) == [.you] }
        uptime += 60
        try await coordinator.resume()
        let pauses = session.record.pauses
        uptime += 8
        them.push(tone(2.5, level: 0.5) + silence(5.5))
        you.push(silence(8))
        let shown = await waitUntil { session.transcript.lines.map(\.track) == [.you, .them] }
        await coordinator.stop()

        XCTAssertTrue(shownInThePause)
        XCTAssertEqual(pauses, [MeetingPause(start: 3, end: 3)], "the audio is ahead of the clock, and the pause does not end before it starts")
        XCTAssertTrue(shown)
    }

    func testTheFirstLineAfterAPauseHasTheTimeOfTheResume() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)

        // The start took half a second, and the audio ends 20 ms before the
        // pause.
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        uptime += 3.02
        clock += 0.52
        await coordinator.pause()
        uptime += 60
        clock += 60
        try await coordinator.resume()
        // The other side speaks at the moment of the resume.
        record(you: silence(3), them: tone(2.5, level: 0.5) + silence(0.5))
        await coordinator.stop()
        let final = try await coordinator.transcript(of: id)
        let copied = try MeetingExport.transcript(record: XCTUnwrap(coordinator.record(id)), segments: final)

        XCTAssertEqual(copied, "[00:00] You: \(longSentence)\n[01:03] Them: Them speaks here.")
    }

    func testTheMicrophoneOpensAgainWhenItGivesNoMoreAudio() async throws {
        let hardware = FakeMicrophoneHardware()
        youSource = MeetingMicCapture(hardwareCatalog: hardware, deviceMonitor: hardware, driverFactory: hardware)
        var notices: [MeetingNotice] = []
        let coordinator = makeCoordinator()
        coordinator.onNotice = { notices.append($0) }
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        let heard = await waitUntil { hardware.deliveredBlockCount >= 10 }

        // Another app changes the sample rate, and Core Audio tells nobody.
        hardware.sampleRate = 24_000
        hardware.level = 0.5
        hardware.stallRunningUnits()
        let delivered = hardware.deliveredBlockCount
        let heardAgain = await waitUntil { hardware.deliveredBlockCount >= delivered + 10 }
        let failure = session.failedTracks[.you]
        await coordinator.stop()
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(heard)
        XCTAssertTrue(heardAgain)
        XCTAssertNil(failure)
        XCTAssertEqual(notices, [], "the same microphone at another rate is no news for the user")
        XCTAssertEqual(final.map(\.text), ["Them speaks here."], "the words at the new rate are in the transcript")
    }

    func testTheMicrophoneRecordsAgainAfterItWasAway() async throws {
        let hardware = FakeMicrophoneHardware()
        hardware.level = roomNoise
        youSource = MeetingMicCapture(hardwareCatalog: hardware, deviceMonitor: hardware, driverFactory: hardware)
        var notices: [MeetingNotice] = []
        let coordinator = makeCoordinator()
        coordinator.onNotice = { notices.append($0) }
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)

        let microphones = hardware.microphones
        hardware.microphones = []
        hardware.notify(.devices)
        let failed = await waitUntil { session.failedTracks[.you] != nil }
        them.push(tone(2.5, level: 0.5) + silence(9.5))
        let callShown = await waitUntil { session.transcript.lines.map(\.text) == ["Them speaks here."] }
        // The check of the device choice, the reopen, and one more start.
        let triedAgain = await waitUntil { hardware.missingMicrophoneCount >= 3 }
        hardware.microphones = microphones
        let returned = await waitUntil { session.failedTracks[.you] == nil }
        await coordinator.stop()

        XCTAssertTrue(failed)
        XCTAssertTrue(callShown, "the lines of the call do not wait for the microphone")
        XCTAssertTrue(triedAgain)
        XCTAssertTrue(returned)
        XCTAssertEqual(notices, [.trackFailed(.you)], "one notice for all tries")
    }

    func testNoTrackStartsAgainWhileTheRecordingIsPausedOrAfterItStopped() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let session = try XCTUnwrap(coordinator.live)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        uptime += 3
        await coordinator.pause()
        you.whileStarting = { [unowned self] in
            uptime += 1
            clock += 1
        }
        uptime += 60
        clock += 60
        you.failsToStart = true
        them.failsToStart = true
        var resumeFailed = false
        do {
            try await coordinator.resume()
        } catch {
            resumeFailed = true
        }
        you.failsToStart = false
        them.failsToStart = false
        let startsAtTheFailure = [you.startCount, them.startCount]
        uptime += 60
        clock += 60
        try await Task.sleep(for: .milliseconds(1_200))
        let startsWhilePaused = [you.startCount, them.startCount]
        let staysPaused = session.isPaused

        try await coordinator.resume()
        let pause = try XCTUnwrap(session.record.pauses.first)
        them.push(tone(1, level: 0.5))
        you.onEvent?(.failed("The microphone stopped."))
        let failed = await waitUntil { session.failedTracks[.you] != nil }
        await coordinator.stop()
        let startsAtTheStop = [you.startCount, them.startCount]
        try await Task.sleep(for: .milliseconds(1_200))
        let startsAfterTheStop = [you.startCount, them.startCount]
        let final = try await coordinator.transcript(of: session.id)

        XCTAssertTrue(resumeFailed)
        XCTAssertTrue(staysPaused)
        XCTAssertEqual(startsWhilePaused, startsAtTheFailure)
        XCTAssertEqual(pause, MeetingPause(start: 3, end: 124), "the failed start is part of the pause, the next one is recorded time")
        XCTAssertTrue(failed)
        XCTAssertEqual(startsAfterTheStop, startsAtTheStop)
        XCTAssertEqual(final.map(\.audioStart), [0, 3 * rate])
    }

    func testARecordingDoesNotStartWithLessThanOneGigabyteFree() async throws {
        freeBytes = 999_999_999
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()

        var manualError: Error?
        do {
            try await coordinator.startMeeting(source: .manual)
        } catch {
            manualError = error
        }
        coordinator.chooseCallStartAction(.recordAutomatically)
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let callRefused = await waitUntil { host.startErrors.count == 1 }
        freeBytes = 1_000_000_000
        try await coordinator.startMeeting(source: .manual)
        let recordsWithRoom = coordinator.live != nil

        XCTAssertEqual(manualError?.localizedDescription, "Not enough free space to record a meeting.")
        XCTAssertTrue(callRefused)
        XCTAssertEqual(host.startErrors, ["Not enough free space to record a meeting."], "the automatic start shows the same alert")
        XCTAssertTrue(recordsWithRoom, "one gigabyte free is enough")
        XCTAssertEqual(coordinator.meetings.count, 1, "a refused start writes no meeting")
        await coordinator.stop()
    }

    func testKeepRecordingFollowsTheCallThatWaits() async throws {
        let coordinator = makeCoordinator()
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()

        hold([], after: 1)
        hold(holding(faceTime), after: 1)
        hold(holding(faceTime), after: 2)
        let cardWhileRecording = coordinator.callCard
        coordinator.keepRecording()
        hold([], after: 1)
        let card = coordinator.callCard

        guard case .callEnded(zoom, silent: false, _, stopsAt: nil) = cardWhileRecording else {
            return XCTFail("no offer while the call-ended card shows, not \(String(describing: cardWhileRecording))")
        }
        guard case .callEnded(faceTime, silent: false, _, stopsAt: nil) = card else {
            return XCTFail("the recording follows the call that waited, so its end shows the card, not \(String(describing: card))")
        }
        await coordinator.stop()
    }

    func testAnAutomaticStartForACallThatEndsBeforeTheRecorderStartsRecordsNothing() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.chooseCallStartAction(.recordAutomatically)
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        // No device change: only the read before the recorder starts sees it.
        microphone.users = []
        try await Task.sleep(for: .seconds(1))

        XCTAssertNil(coordinator.live, "a call that ends before the recorder starts stops the start")
        XCTAssertEqual(coordinator.meetings, [], "the start leaves no meeting")
        XCTAssertEqual(host.startErrors, [], "no alert")
        XCTAssertEqual(recordingEvents, [])
    }

    func testACallThatStartsWhileAMeetingStartsAsksAfterTheStart() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.chooseCallStartAction(.recordAutomatically)
        host.holdsAccess = true
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let zoomStartWaits = await waitUntil { host.waitsForAccess }
        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        host.answerAccess(true)
        let teamsAsks = await waitUntil { if case .offer(teams, _, _) = coordinator.callCard { true } else { false } }

        XCTAssertTrue(zoomStartWaits)
        XCTAssertEqual(coordinator.live?.record.callAppBundleID, zoom.bundleID)
        XCTAssertTrue(teamsAsks, "the Teams call that started during the Zoom start asks after it")
        await coordinator.stop()
    }

    func testTwoCallsThatStartInOneReadRecordOneAndAskForTheOther() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.chooseCallStartAction(.recordAutomatically)
        hold(holding(zoom, teams))
        hold(holding(zoom, teams), after: 2)
        let otherAsks = await waitUntil {
            guard let recorded = coordinator.live?.record.callAppBundleID, case let .offer(offered, _, _) = coordinator.callCard else { return false }
            return Set([recorded, offered.bundleID]) == [zoom.bundleID, teams.bundleID]
        }

        XCTAssertTrue(otherAsks, "one call records, and the other asks after its start")
        XCTAssertEqual(recordingEvents, ["started none"])
        await coordinator.stop()
    }

    func testABrowserCallWhoseOfferTheAutomaticStartClosedAsksAgain() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.chooseCallStartAction(.recordAutomatically)
        hold(holding(chrome))
        hold(holding(chrome, zoom), after: MeetingCallWatch.browserDelay - MeetingCallWatch.callAppDelay)
        // Zoom and the browser, which names no call service, become calls
        // in one read: the browser asks, and Zoom starts.
        hold(holding(chrome, zoom), after: MeetingCallWatch.callAppDelay)
        microphone.browserShowsMeeting = true
        let zoomRecords = await waitUntil { coordinator.live != nil }
        // The start postponed the browser call after the read loop chose its
        // interval: a device change reads now.
        hold(holding(chrome, zoom))
        let chromeAsks = await waitUntil {
            coordinator.live?.record.callAppBundleID == zoom.bundleID && coordinator.callCard == .offer(chrome, event: nil, confirmed: false)
        }

        XCTAssertTrue(zoomRecords)
        XCTAssertTrue(chromeAsks, "the browser call asks again after the Zoom recording starts, and stays a call that names no call service")
        await coordinator.stop()
    }

    func testACallThatStartsWhileAMeetingStopsRecordsAfterTheStop() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let cancel = Task { await coordinator.cancelAutomaticRecording() }
        await Task.yield()
        // The Teams call starts while the canceled recording cleans up.
        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        let startedDuringTheStop = coordinator.live?.record.callAppBundleID == zoom.bundleID && coordinator.callCard == nil
        await cancel.value
        let teamsRecords = await waitUntil { coordinator.live?.record.callAppBundleID == teams.bundleID }

        XCTAssertTrue(startedDuringTheStop, "the Teams call started while the canceled recording cleaned up")
        XCTAssertTrue(teamsRecords, "the Teams call waits for the stop, and Record Automatically records it")
        XCTAssertEqual(recordingEvents, ["started none", "ended", "started none"])
        await coordinator.stop()
    }

    func testAManualStartThatFollowsACallThatStartedDuringItDoesNotRecordItAfterTheStop() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.chooseCallStartAction(.recordAutomatically)
        host.holdsAccess = true
        let start = Task { try await coordinator.startMeeting(source: .manual) }
        let startWaits = await waitUntil { host.waitsForAccess }
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        host.answerAccess(true)
        try await start.value
        let followsZoom = await waitUntil { coordinator.live?.record.callAppBundleID == zoom.bundleID }
        await coordinator.stop()
        hold(holding(zoom), after: 1)
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertTrue(startWaits)
        XCTAssertTrue(followsZoom, "the manual recording follows the Zoom call")
        XCTAssertNil(coordinator.live, "the stopped recording does not start again for the Zoom call")
        XCTAssertEqual(recordingEvents, ["started none", "ended"])
    }

    func testACallThatStartsWhileAMeetingStartsRecordsWhenTheStartFails() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        coordinator.chooseCallStartAction(.recordAutomatically)
        host.holdsAccess = true
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let zoomStartWaits = await waitUntil { host.waitsForAccess }
        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        host.answerAccess(false)
        let teamsRecords = await waitUntil { coordinator.live?.record.callAppBundleID == teams.bundleID }

        XCTAssertTrue(zoomStartWaits)
        XCTAssertEqual(host.startErrors.count, 1, "the Zoom start failed")
        XCTAssertTrue(teamsRecords, "the Teams call that started during the failed start records")
        await coordinator.stop()
    }

    func testAnotherCallThatWaitsDuringTheCountdownStartsAfterTheCallThatCameBackStops() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)

        // Zoom ends, a Teams call starts during the countdown, and Zoom
        // comes back.
        hold([], after: 1)
        hold(holding(teams), after: 1)
        hold(holding(teams), after: 2)
        hold(holding(teams, zoom), after: 1)
        hold(holding(teams, zoom), after: 2)
        let followsZoom = await waitUntil { coordinator.callCard == nil }
        let liveAfterTheReturn = coordinator.live?.id
        await coordinator.stop()
        let teamsRecords = await waitUntil { coordinator.live?.record.callAppBundleID == teams.bundleID }
        await coordinator.stop()

        XCTAssertTrue(followsZoom, "the recording follows Zoom and the call-ended card closes")
        XCTAssertEqual(liveAfterTheReturn, id)
        XCTAssertTrue(teamsRecords, "Teams waited for the stop, and Record Automatically starts it then")
    }

    func testACallThatComesBackDuringTheCountdownKeepsTheRecording() async throws {
        cardDurations.stop = 0.5
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)

        hold([], after: 1)
        let cardAfterTheEnd = coordinator.callCard
        hold(holding(zoom), after: 10)
        hold(holding(zoom), after: 2)
        let cardAfterTheReturn = coordinator.callCard
        try await Task.sleep(for: .milliseconds(700))
        let liveAfterTheCountdown = coordinator.live?.id
        // Zoom ends again, and a Teams call starts during that countdown.
        hold([], after: 60)
        hold(holding(teams), after: 1)
        hold(holding(teams), after: 2)
        let cardAfterTeams = coordinator.callCard
        let teamsRecords = await waitUntil { coordinator.live.map { $0.id != id } ?? false }
        let teamsRecording = coordinator.live?.record.callAppBundleID
        await coordinator.stop()

        // An offer recording follows a browser call, which ends and comes
        // back in a tab whose title names no call service.
        hold(holding(chrome), after: 1)
        hold(holding(chrome), after: MeetingCallWatch.browserDelay)
        await coordinator.recordOfferedCall()
        XCTAssertNotNil(coordinator.live, "Record starts the offer recording")
        hold([], after: 1)
        hold(holding(chrome), after: 1)
        hold(holding(chrome), after: MeetingCallWatch.browserDelay)
        let cardAfterTheBrowserReturn = coordinator.callCard
        await coordinator.stop()

        guard case .callEnded(zoom, silent: false, _, stopsAt: .some) = cardAfterTheEnd else {
            return XCTFail("the call end starts the countdown, not \(String(describing: cardAfterTheEnd))")
        }
        if case .callEnded = cardAfterTheReturn {
            XCTFail("the card closes when the same call comes back")
        }
        XCTAssertEqual(liveAfterTheCountdown, id, "the countdown of the first end does not stop the recording")
        guard case .callEnded(zoom, silent: false, _, stopsAt: .some) = cardAfterTeams else {
            return XCTFail("the recording followed Zoom again, and a call of another app waits, not \(String(describing: cardAfterTeams))")
        }
        XCTAssertTrue(teamsRecords, "the countdown stops the recording, and the call that waited records")
        XCTAssertEqual(teamsRecording, teams.bundleID)
        guard case .callEnded(chrome, silent: false, _, stopsAt: nil) = cardAfterTheBrowserReturn else {
            return XCTFail("a browser use that is not a confirmed call waits, not \(String(describing: cardAfterTheBrowserReturn))")
        }
    }

    func testARejoinWithinTwoMinutesContinuesTheSameMeeting() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        let sync = calendarEvent("Weekly product sync", in: -60, link: "https://us02web.zoom.us/j/8421")
        calendar.access = .granted
        calendar.events = [sync]
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 1 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }
        let before = try XCTUnwrap(coordinator.record(id))

        // Zoom comes back 70 s after the end, and is gone again when the
        // recorder would start.
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        // No device change: only the read before the recorder starts sees it.
        microphone.users = []
        var readDuringTheStart = false
        microphone.onRead = { readDuringTheStart = readDuringTheStart || coordinator.continuingID != nil }
        let stopped = await waitUntil { readDuringTheStart && coordinator.continuingID == nil }
        microphone.onRead = nil
        let liveAfterTheShortReturn = coordinator.live
        let afterTheShortReturn = await store.record(id)
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let rejoined = await waitUntil { coordinator.live?.id == id }
        let cardAfterTheRejoin = coordinator.callCard
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let lines = try await coordinator.transcript(of: id)

        XCTAssertTrue(summarized)
        XCTAssertTrue(stopped)
        XCTAssertNil(liveAfterTheShortReturn, "a call that ends before the recorder starts stops the start")
        XCTAssertEqual(afterTheShortReturn, before, "the meeting on disk stays as it was")
        XCTAssertTrue(rejoined, "the same call of the same event continues the meeting")
        XCTAssertNil(cardAfterTheRejoin, "no started-automatically card")
        XCTAssertTrue(finished)
        XCTAssertEqual(lines.map(\.text), [longSentence, "We add the budget numbers next week."])
        XCTAssertEqual(coordinator.meetings.map(\.id), [id], "one meeting")
        XCTAssertEqual(recordingEvents, ["started none", "ended", "started rejoin", "ended"])
        XCTAssertEqual(host.startErrors, [])
    }

    func testARejoinWithNoEventAsksFirstAndALaterCallStartsANewMeeting() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard
        await coordinator.recordOfferedCall()
        let continued = coordinator.live?.id
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let cardAtTheSecondEnd = coordinator.callCard
        await coordinator.stopEndedCall()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let lines = try await coordinator.transcript(of: id)

        clock += 130
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let startedNew = await waitUntil { coordinator.live.map { $0.id != id } ?? false }
        let cardOfTheNewMeeting = coordinator.callCard
        await coordinator.stop()

        XCTAssertTrue(summarized)
        XCTAssertEqual(offered, .offer(zoom, event: nil, confirmed: true), "with no event on either side, Record Automatically asks")
        XCTAssertEqual(continued, id, "Record continues the meeting")
        guard case .callEnded(zoom, silent: false, _, stopsAt: nil) = cardAtTheSecondEnd else {
            return XCTFail("the continued recording is an offer recording: no countdown, not \(String(describing: cardAtTheSecondEnd))")
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(lines.map(\.text), [longSentence, "We add the budget numbers next week."])
        XCTAssertTrue(startedNew, "a call 130 s after the end starts a new meeting")
        guard case .startedAutomatically(zoom, _) = cardOfTheNewMeeting else {
            return XCTFail("the new meeting shows its card, not \(String(describing: cardOfTheNewMeeting))")
        }
        XCTAssertEqual(recordingEvents, ["started none", "ended", "started rejoin", "ended", "started none", "ended"])
    }

    func testAnOfferCountsTheTwoMinutesToTheClickOnRecord() async throws {
        useWords([0.3: longSentence])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        await coordinator.stopEndedCall()
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        clock += 110
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard
        clock += 15
        await coordinator.recordOfferedCall()
        let recording = coordinator.live?.id
        await coordinator.stop()

        XCTAssertTrue(summarized)
        XCTAssertEqual(offered, .offer(zoom, event: nil, confirmed: true), "the offer shows 110 s after the end")
        XCTAssertNotNil(recording)
        XCTAssertNotEqual(recording, id, "Record 125 s after the end starts a new meeting")
    }

    func testARejoinStopsTheSummaryAndOneSummaryCoversBothParts() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        cardDurations.stop = 0.3
        await summaryModel.close()
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarizing = await waitUntil { await self.summaryModel.waiting && coordinator.record(id)?.status == .summarizing }

        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let continued = coordinator.live?.id
        let stopped = await waitUntil { await !self.summaryModel.waiting }
        let requestsBefore = await summaryModel.kinds.count
        await summaryModel.open()
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let kinds = Array(await summaryModel.kinds.dropFirst(requestsBefore))
        let inputs = Array(await summaryModel.inputs.dropFirst(requestsBefore))
        let summary = try await store.savedSummary(of: id)

        XCTAssertTrue(summarizing)
        XCTAssertEqual(continued, id, "a meeting whose summary runs continues: the start stops the summary")
        XCTAssertTrue(stopped, "the summary that ran has stopped")
        XCTAssertTrue(finished)
        let parts = zip(kinds, inputs).filter { $0.0 == .part(number: 1, count: 1) }.map(\.1)
        XCTAssertEqual(parts.count, 1, "one summary after the continuation")
        XCTAssertTrue(parts.allSatisfy { $0.contains(longSentence) && $0.contains("We add the budget numbers next week.") }, "it covers both parts")
        XCTAssertNotNil(summary)
    }

    func testACallThatComesBackNearTheNextEventStaysInItsMeeting() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        let sync = calendarEvent("Weekly product sync", in: -60, link: "https://us02web.zoom.us/j/8421")
        let review = calendarEvent("Design review", in: 1_740, link: "https://us02web.zoom.us/j/9932")
        calendar.access = .granted
        calendar.events = [sync, review]
        cardDurations.stop = 0.5
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 2 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        let firstEvent = coordinator.live?.record.event?.id
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))

        // 21 minutes in, the review starts in 8 minutes, nearer than the
        // start of the sync.
        clock += 1_200
        hold([], after: 1)
        hold(holding(zoom), after: 10)
        hold(holding(zoom), after: 2)
        try await Task.sleep(for: .milliseconds(700))
        let liveAfterTheCountdown = coordinator.live?.id
        hold([], after: 60)
        let stopped = await waitUntil { coordinator.live == nil }
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let rejoined = await waitUntil { coordinator.live?.id == id }
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        await coordinator.stop()

        XCTAssertEqual(firstEvent, sync.id)
        XCTAssertEqual(liveAfterTheCountdown, id, "the call that comes back during the countdown stays in the meeting of the sync")
        XCTAssertTrue(stopped)
        XCTAssertTrue(summarized)
        XCTAssertTrue(rejoined, "the call that comes back after the stop continues the meeting of the sync")
        XCTAssertEqual(coordinator.meetings.map(\.id), [id], "one meeting")
    }

    func testARejoinThatCannotContinueStartsANewMeetingForTheCall() async throws {
        let sync = calendarEvent("Weekly product sync", in: -60, link: "https://us02web.zoom.us/j/8421")
        let review = calendarEvent("Design review", in: 1_740, link: "https://us02web.zoom.us/j/9932")
        calendar.access = .granted
        calendar.events = [sync, review]
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings {
            $0.calendarConnected = true
            $0.audioRetention = .sevenDays
        }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 2 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        // The call ends 21 minutes in, when the review starts nearer.
        clock += 1_200
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }
        try FileManager.default.removeItem(at: store.audioURL(.them, for: id))
        let before = try XCTUnwrap(coordinator.record(id))

        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let startedNew = await waitUntil { coordinator.live.map { $0.id != id } ?? false }
        let card = coordinator.callCard
        let newEvent = coordinator.live?.record.event?.id
        await coordinator.stop()
        let after = await store.record(id)

        XCTAssertTrue(summarized)
        XCTAssertEqual(host.textEditingEnds, 1, "the rejoin was tried")
        XCTAssertTrue(startedNew, "a meeting whose audio is partly gone cannot continue, and the call gets a new meeting")
        guard case .startedAutomatically(zoom, _) = card else {
            return XCTFail("the new meeting is an automatic start, not \(String(describing: card))")
        }
        XCTAssertEqual(newEvent, sync.id, "the new meeting links to the event of the rejoin, not to the review")
        XCTAssertEqual(after, before, "the earlier meeting stays as it was")
        XCTAssertEqual(host.startErrors, [])
        XCTAssertEqual(recordingEvents, ["started none", "ended", "started none", "ended"], "the new meeting is not a continuation")
    }

    func testAnOfferAfterTheTwoMinutesNamesTheEventOfTheCall() async throws {
        let sync = calendarEvent("Weekly product sync", in: -60)
        let review = calendarEvent("Design review", in: 1_740, link: "https://us02web.zoom.us/j/9932")
        calendar.access = .granted
        calendar.events = [sync, review]
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 2 }
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        let id = try XCTUnwrap(coordinator.live?.id)
        let firstEvent = coordinator.live?.record.event?.id
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        await coordinator.stopEndedCall()

        // 20 minutes later the sync still runs, and the review, whose call
        // link Zoom runs, starts in 8 minutes.
        clock += 1_200
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let offered = coordinator.callCard
        await coordinator.recordOfferedCall()
        let recording = coordinator.live?.id
        let newEvent = coordinator.live?.record.event?.id
        await coordinator.stop()

        XCTAssertEqual(firstEvent, sync.id)
        XCTAssertEqual(offered, .offer(zoom, event: review, confirmed: true), "past the two minutes the ended meeting does not choose the event")
        XCTAssertNotEqual(recording, id)
        XCTAssertEqual(newEvent, review.id)
    }

    func testACallThatComesBackAfterItsEventEndsAsksFirst() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        let sync = calendarEvent("Weekly product sync", in: -60, minutes: 1.5, link: "https://us02web.zoom.us/j/8421")
        calendar.access = .granted
        calendar.events = [sync]
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 1 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        let firstEvent = coordinator.live?.record.event?.id
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        // 70 s after the end the sync is over, and no other event runs.
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let card = coordinator.callCard
        let liveBeforeTheClick = coordinator.live
        await coordinator.recordOfferedCall()
        let continued = coordinator.live?.id
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let lines = try await coordinator.transcript(of: id)

        XCTAssertEqual(firstEvent, sync.id)
        XCTAssertTrue(summarized)
        XCTAssertEqual(card, .offer(zoom, event: nil, confirmed: true), "a call after its event may be another meeting, so Record Automatically asks")
        XCTAssertNil(liveBeforeTheClick)
        XCTAssertEqual(continued, id, "Record continues the meeting of the sync")
        XCTAssertTrue(finished)
        XCTAssertEqual(lines.map(\.text), [longSentence, "We add the budget numbers next week."])
        XCTAssertEqual(coordinator.meetings.map(\.id), [id], "one meeting")
    }

    func testAnUnansweredRejoinOfferStartsANewMeetingOnlyWithRecordAutomatically() async throws {
        let sync = calendarEvent("Weekly product sync", in: -60, minutes: 1.5, link: "https://us02web.zoom.us/j/8421")
        calendar.access = .granted
        let lunch = calendarEvent("Lunch", in: 600)
        calendar.events = [sync, lunch]
        cardDurations.stop = 0.3
        cardDurations.offer = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let loaded = await waitUntil { coordinator.agenda.upcoming.count == 2 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        let firstEvent = coordinator.live?.record.event?.id
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        // The sync is over. An Ask card closes and records nothing, also when
        // Record Automatically is chosen while it shows.
        coordinator.chooseCallStartAction(.ask)
        clock += 40
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let askCard = coordinator.callCard
        coordinator.chooseCallStartAction(.recordAutomatically)
        let askClosed = await waitUntil { coordinator.callCard == nil }
        try await Task.sleep(for: .seconds(1))
        let liveAfterAsk = coordinator.live
        hold([], after: 1)

        clock += 20
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let automaticCard = coordinator.callCard
        let startedNew = await waitUntil {
            guard case .startedAutomatically = coordinator.callCard else { return false }
            return coordinator.live.map { $0.id != id } ?? false
        }
        let cardOfTheNewMeeting = coordinator.callCard
        let eventOfTheNewMeeting = coordinator.live?.record.event
        await coordinator.stop()

        XCTAssertTrue(loaded)
        XCTAssertEqual(firstEvent, sync.id)
        XCTAssertTrue(summarized)
        XCTAssertEqual(askCard, .offer(zoom, event: nil, confirmed: true))
        XCTAssertTrue(askClosed)
        XCTAssertNil(liveAfterAsk, "with Ask, an unanswered card records nothing")
        XCTAssertEqual(automaticCard, .offer(zoom, event: nil, confirmed: true), "a call after its event asks first")
        XCTAssertTrue(startedNew, "with Record Automatically, an unanswered card starts a new meeting: a lost recording is worse than a split")
        guard case .startedAutomatically(zoom, _) = cardOfTheNewMeeting else {
            return XCTFail("the new meeting shows its Cancel card, not \(String(describing: cardOfTheNewMeeting))")
        }
        XCTAssertNil(eventOfTheNewMeeting, "the card named no event, so the new meeting is not for lunch")
        XCTAssertEqual(coordinator.meetings.count, 2)
        XCTAssertEqual(recordingEvents, ["started none", "ended", "started none", "ended"])
    }

    func testACallThatRunsLateIntoAnEventWithNoCallLinkAsksFirst() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        let sync = calendarEvent("Weekly product sync", in: -60, minutes: 1.5, link: "https://us02web.zoom.us/j/8421")
        let lunch = calendarEvent("Lunch", in: 600)
        calendar.access = .granted
        calendar.events = [sync, lunch]
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let loaded = await waitUntil { coordinator.agenda.upcoming.count == 2 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        let firstEvent = coordinator.live?.record.event?.id
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        // The sync is over, and lunch starts in under 15 minutes.
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let card = coordinator.callCard
        await coordinator.recordOfferedCall()
        let continued = coordinator.live?.id
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let lines = try await coordinator.transcript(of: id)

        XCTAssertTrue(loaded)
        XCTAssertEqual(firstEvent, sync.id)
        XCTAssertTrue(summarized)
        XCTAssertEqual(card, .offer(zoom, event: nil, confirmed: true), "lunch has no Zoom link, so the call is not for lunch")
        XCTAssertEqual(continued, id, "Record continues the meeting of the sync")
        XCTAssertTrue(finished)
        XCTAssertEqual(lines.map(\.text), [longSentence, "We add the budget numbers next week."])
        XCTAssertEqual(coordinator.meetings.map(\.id), [id], "one meeting")
    }

    func testAnUnansweredStopAndRecordOfferRecordsNothingAfterTheRecordingStops() async throws {
        cardDurations.offer = 1
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        hold(holding(zoom, teams), after: 1)
        hold(holding(zoom, teams), after: 2)
        let card = coordinator.callCard
        await coordinator.stop()
        let cardAfterTheStop = coordinator.callCard
        let closed = await waitUntil {
            guard case .offer = coordinator.callCard else { return true }
            return false
        }
        try await Task.sleep(for: .seconds(1))

        XCTAssertEqual(card, .offer(teams, event: nil, confirmed: true), "a call during a recording gets Stop and Record")
        XCTAssertEqual(cardAfterTheStop, card, "the offer outlives the recording")
        XCTAssertTrue(closed, "the offer closes with no answer")
        XCTAssertNil(coordinator.live, "only the question that replaces a rejoin records with no answer")
    }

    func testACallThatComesBackDuringTheCountdownAfterItsEventEndsKeepsTheRecording() async throws {
        let sync = calendarEvent("Weekly product sync", in: -60, minutes: 1.5, link: "https://us02web.zoom.us/j/8421")
        calendar.access = .granted
        calendar.events = [sync]
        cardDurations.stop = 0.5
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 1 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))

        // The sync ended 30 s ago when the call drops and comes back.
        clock += 60
        hold([], after: 1)
        hold(holding(zoom), after: 10)
        hold(holding(zoom), after: 2)
        let cardAfterTheReturn = coordinator.callCard
        try await Task.sleep(for: .milliseconds(700))
        let liveAfterTheCountdown = coordinator.live?.id
        await coordinator.stop()

        if case .callEnded = cardAfterTheReturn {
            XCTFail("the card closes when the call comes back")
        }
        XCTAssertEqual(liveAfterTheCountdown, id, "the recording follows the call: a stop now would split the meeting, because it cannot continue before its transcript is written")
        XCTAssertEqual(coordinator.meetings.map(\.id), [id], "one meeting")
    }

    func testACallWhoseEventIsGoneAsksFirst() async throws {
        let sync = calendarEvent("Weekly product sync", in: -60, link: "https://us02web.zoom.us/j/8421")
        calendar.access = .granted
        calendar.events = [sync]
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 1 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        // The sync still runs, but the calendar no longer shows it.
        coordinator.updateSettings { $0.calendarConnected = false }
        let cleared = await waitUntil { coordinator.agenda.upcoming.isEmpty }
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let card = coordinator.callCard
        let liveBeforeTheClick = coordinator.live
        await coordinator.recordOfferedCall()
        let continued = coordinator.live?.id
        await coordinator.stop()

        XCTAssertTrue(summarized)
        XCTAssertTrue(cleared)
        XCTAssertEqual(card, .offer(zoom, event: nil, confirmed: true), "a missing event is not another event, so Record Automatically asks")
        XCTAssertNil(liveBeforeTheClick)
        XCTAssertEqual(continued, id, "Record continues the meeting")
    }

    func testACallBackDuringAnotherEventLinksThatEventAndNotTheNearerOneWithNoLink() async throws {
        let sync = calendarEvent("Weekly product sync", in: -60, minutes: 1.5, link: "https://us02web.zoom.us/j/8421")
        let review = calendarEvent("Design review", in: 20, minutes: 45)
        let lunch = calendarEvent("Lunch", in: 120)
        calendar.access = .granted
        calendar.events = [sync, review, lunch]
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        let loaded = await waitUntil { coordinator.agenda.upcoming.count == 3 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        let firstEvent = coordinator.live?.record.event?.id
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        // 70 s after the end: the sync is over, the review runs, and lunch
        // starts nearer than the review started.
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let startedNew = await waitUntil { coordinator.live.map { $0.id != id } ?? false }
        let newEvent = coordinator.live?.record.event?.id
        await coordinator.stop()

        XCTAssertTrue(loaded)
        XCTAssertEqual(firstEvent, sync.id)
        XCTAssertTrue(summarized)
        XCTAssertTrue(startedNew, "an event that runs is another meeting, also with no call link")
        XCTAssertEqual(newEvent, review.id, "lunch has not started and has no Zoom link, so it is not the event of the call")
    }

    func testACallForTheNextEventStartsANewMeeting() async throws {
        let sync = calendarEvent("Weekly product sync", in: -30, minutes: 1.5, link: "https://us02web.zoom.us/j/8421")
        let review = calendarEvent("Design review", in: 300, link: "https://us02web.zoom.us/j/9932")
        calendar.access = .granted
        calendar.events = [sync, review]
        cardDurations.stop = 0.3
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.calendarConnected = true }
        await coordinator.start()
        _ = await waitUntil { coordinator.agenda.upcoming.count == 2 }
        await startAutomatically(coordinator)
        let id = try XCTUnwrap(coordinator.live?.id)
        let firstEvent = coordinator.live?.record.event?.id
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        hold([], after: 1)
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }

        // 70 s after the end: the sync is over, and the review starts soon
        // with a Zoom link.
        clock += 70
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let startedNew = await waitUntil { coordinator.live.map { $0.id != id } ?? false }
        let newEvent = coordinator.live?.record.event?.id
        await coordinator.stop()

        XCTAssertTrue(summarized)
        XCTAssertEqual(firstEvent, sync.id)
        XCTAssertTrue(startedNew, "a call for another event is another meeting")
        XCTAssertEqual(newEvent, review.id)
    }

    func testKeptAudioGoesAtTheFirstLaunchAfterItsTime() async throws {
        let cases: [(status: MeetingStatus, keep: MeetingAudioRetention, endedDaysAgo: Double, kept: Bool)] = [
            (.done, .untilTranscript, 0, false),
            (.done, .sevenDays, 6, true),
            (.done, .sevenDays, 8, false),
            (.noSpeech, .thirtyDays, 29, true),
            (.summaryFailed, .thirtyDays, 31, false),
            (.notTranscribed, .untilTranscript, 31, true),
        ]
        for (status, keep, days, kept) in cases {
            let meeting = try await finishedMeeting(status: status, endedDaysAgo: days)
            let coordinator = makeCoordinator()
            coordinator.updateSettings { $0.audioRetention = keep }

            await coordinator.start()

            let label = "\(status) with \(keep), \(days) days after the meeting"
            XCTAssertEqual(!store.audioTracks(of: meeting.id).isEmpty, kept, label)
            XCTAssertEqual(coordinator.audioOnMac.contains(meeting.id), kept, label)
        }
    }

    func testThePageOffersNoPlayerForAudioThatGoesWhenThePassEnds() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.transcriptModel = .cohereTranscribe2 }
        await transcriptEngine.holdUnloads()
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        them.push(silence(3))
        let stopping = Task { await coordinator.stop() }
        let final = await waitUntil { coordinator.record(id)?.status.hasFinalTranscript == true }
        let offered = try coordinator.hasPlayableAudio(XCTUnwrap(coordinator.record(id)))
        if offered {
            // The player bar opens the audio when the page shows it.
            coordinator.playback.open(id)
        }
        let audioDuringPass = !store.audioTracks(of: id).isEmpty
        await transcriptEngine.releaseUnloads()
        await stopping.value
        let deleted = await waitUntil { store.audioTracks(of: id).isEmpty }

        XCTAssertTrue(final)
        XCTAssertTrue(audioDuringPass, "the pass still holds the audio")
        XCTAssertFalse(offered, "Until the Transcript Is Ready: no player for audio that goes when the pass ends")
        XCTAssertTrue(deleted)
        XCTAssertNil(coordinator.playback.meetingID)
    }

    func testACheckKeepsAudioThatPlaysAndClosesAPlayerThatDoesNot() async throws {
        let paused = try await finishedMeeting(status: .done, endedDaysAgo: 6)
        let playing = try await finishedMeeting(status: .done, endedDaysAgo: 8)
        // Older, so the check gets to it after the meeting that plays.
        let older = try await finishedMeeting(status: .done, endedDaysAgo: 9)
        let coordinator = makeCoordinator()
        coordinator.updateSettings { $0.audioRetention = .thirtyDays }
        await coordinator.start()
        coordinator.updateSettings { $0.audioRetention = .sevenDays }
        let expired = try XCTUnwrap(coordinator.record(older.id))
        let expiredPlays = coordinator.hasPlayableAudio(expired)
        let expiredTranscribesAgain = coordinator.canTranscribeAgain(expired)
        func importTranscript(_ name: String) throws {
            try coordinator.importFile(transcriptFile(name, "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nWe ship on Friday.\n"))
        }

        coordinator.playback.open(playing.id)
        coordinator.playback.play()
        try importTranscript("sync.vtt")
        let firstCheckEnded = await waitUntil { store.audioTracks(of: older.id).isEmpty }
        let playingAudioLeft = !store.audioTracks(of: playing.id).isEmpty
        let stillPlaying = coordinator.playback.isPlaying && coordinator.playback.meetingID == playing.id
        coordinator.playback.open(paused.id)
        clock += 2 * 24 * 60 * 60
        let offeredWhileOpen = try coordinator.hasPlayableAudio(XCTUnwrap(coordinator.record(paused.id)))
        try importTranscript("review.vtt")
        let pausedDeleted = await waitUntil { store.audioTracks(of: paused.id).isEmpty }

        XCTAssertFalse(expiredPlays, "no player for audio that the next check deletes")
        XCTAssertTrue(expiredTranscribesAgain, "Transcribe Again reads the audio while it is on the Mac")
        XCTAssertTrue(firstCheckEnded)
        XCTAssertTrue(playingAudioLeft, "the audio that plays stays until the next check")
        XCTAssertTrue(stillPlaying)
        XCTAssertTrue(offeredWhileOpen, "an open player stays until a check")
        XCTAssertTrue(pausedDeleted, "an open player that does not play keeps no audio")
        XCTAssertNil(coordinator.playback.meetingID)
    }

    func testAMeetingPastKeepTranscriptsLosesItsTranscriptAndKeepsTheSummaryAndNotes() async throws {
        let meeting = try await finishedMeeting(status: .done, endedDaysAgo: 20)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "We ship the Android release on Thursday."), to: meeting.id)
        try await store.saveNotes("Ask legal.", for: meeting.id)
        try await store.saveSummary("## Overview\nShip Thursday.", for: meeting.id)
        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:00]."])
        let before = makeCoordinator()
        before.updateSettings { $0.audioRetention = .thirtyDays }
        await before.start()
        try await ask("When do we ship the Android release?", about: meeting.id, in: before)
        let answered = await waitUntil { before.asks.answers[meeting.id] != nil }
        await before.textSaves.finish(meeting.id)
        let savedAnswer = await store.answer(of: meeting.id)

        let coordinator = makeCoordinator()
        coordinator.updateSettings {
            $0.transcriptRetention = .sevenDays
            $0.audioRetention = .thirtyDays
        }
        await coordinator.start()
        await coordinator.textSaves.finish(meeting.id)
        let record = try XCTUnwrap(coordinator.record(meeting.id))
        let requests = await summaryModel.kinds.count
        let asked = try await ask("When do we ship the Android release?", about: meeting.id, in: coordinator)
        XCTAssertTrue(coordinator.askLibrary(.question("When do we ship the Android release?"), in: .all))
        let libraryAnswered = await waitUntil { coordinator.asks.libraryAnswer != nil }
        await coordinator.regenerate(meeting.id)

        XCTAssertTrue(answered)
        XCTAssertNotNil(savedAnswer, "the Ask before read the transcript and saved its answer")
        XCTAssertEqual(record.transcriptDeletedAt, clock)
        XCTAssertEqual(record.status, .done)
        let transcript = try await coordinator.transcript(of: meeting.id)
        let notes = try await coordinator.notes(of: meeting.id)
        let summary = try await coordinator.summary(of: meeting.id)
        let answerAfter = await store.answer(of: meeting.id)
        XCTAssertEqual(transcript, [])
        XCTAssertEqual(notes, "Ask legal.")
        XCTAssertEqual(summary, "## Overview\nShip Thursday.")
        XCTAssertEqual(store.audioTracks(of: meeting.id), [], "the audio goes with the transcript, though Keep meeting audio says 30 days")
        XCTAssertFalse(coordinator.audioOnMac.contains(meeting.id))
        XCTAssertNil(answerAfter)
        XCTAssertNil(coordinator.asks.answers[meeting.id])
        XCTAssertEqual(record.askUnavailableText, "The transcript was deleted, so Ask can’t answer about this meeting.")
        XCTAssertEqual(record.transcriptDeletedText, "The transcript was deleted on \(clock.formatted(date: .long, time: .omitted)).")
        XCTAssertFalse(asked)
        XCTAssertTrue(libraryAnswered)
        guard case .noMeetings = coordinator.asks.libraryAnswer?.content else { return XCTFail("Ask your meetings skips the meeting") }
        let requestsAfter = await summaryModel.kinds.count
        XCTAssertEqual(requestsAfter, requests, "no Ask, Ask your meetings or Regenerate reaches a model")
        XCTAssertEqual(coordinator.record(meeting.id)?.status, .done)

        let cases: [(status: MeetingStatus, keep: MeetingTranscriptRetention, endedDaysAgo: Double, trashed: Bool, kept: Bool)] = [
            (.done, .untilDeleted, 400, false, true),
            (.done, .thirtyDays, 29, false, true),
            (.noSpeech, .sevenDays, 8, false, false),
            // A failed summary with no summary before it keeps the transcript for Try Again.
            (.summaryFailed, .oneYear, 366, false, true),
            (.notTranscribed, .sevenDays, 30, false, true),
            (.done, .sevenDays, 30, true, true),
        ]
        for (status, keep, days, trashed, kept) in cases {
            let meeting = try await finishedMeeting(status: status, endedDaysAgo: days)
            try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: meeting.id)
            if status == .summaryFailed {
                try await store.update(meeting.id) { $0.summaryFailure = .modelError }
            }
            if trashed {
                try await store.update(meeting.id) { $0.trashedAt = self.clock }
            }
            let coordinator = makeCoordinator()
            coordinator.updateSettings { $0.transcriptRetention = keep }

            await coordinator.start()

            let label = "\(status) with \(keep), \(days) days after the meeting\(trashed ? ", in the Trash" : "")"
            let lines = try await store.savedSegments(of: meeting.id)
            XCTAssertEqual(lines.map(\.text), kept ? ["Old words."] : [], label)
        }
    }

    func testKeepTranscriptsWaitsForAnOpenPageAndCountsAnImportFromTheImport() async throws {
        let meeting = try await finishedMeeting(status: .done, endedDaysAgo: 10)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: meeting.id)
        let file = try transcriptFile("old_call_otter_ai.txt", """
        Ana Ruiz  0:05
        Hello there.
        """, created: clock.addingTimeInterval(-400 * 24 * 60 * 60), modified: clock.addingTimeInterval(-400 * 24 * 60 * 60))
        let coordinator = makeCoordinator()
        coordinator.updateSettings { $0.transcriptRetention = .sevenDays }
        coordinator.pageOnScreen = meeting.id
        await coordinator.start()
        let keptWhileOpen = try await coordinator.transcript(of: meeting.id)

        coordinator.pageOnScreen = nil
        coordinator.importFile(file)
        let card = try XCTUnwrap(coordinator.imports.first)
        let checked = await waitUntil { coordinator.record(meeting.id)?.transcriptDeletedAt != nil }
        let imported = try XCTUnwrap(coordinator.record(card.id))
        let importedLines = try await coordinator.transcript(of: card.id)

        XCTAssertEqual(keptWhileOpen.map(\.text), ["Old words."], "the page on screen keeps its transcript until the next check")
        XCTAssertTrue(checked, "the check after the import deletes the transcript of the page that closed")
        XCTAssertEqual(imported.status, .noSpeech)
        XCTAssertEqual(imported.transcriptWrittenAt, clock)
        XCTAssertNil(imported.transcriptDeletedAt, "7 days count from the import, not from the file 400 days ago")
        XCTAssertEqual(importedLines.map(\.text), ["Hello there."])
    }

    func testFinishTranscriptOfAnOldMeetingKeepsTheTranscriptThatItWrites() async throws {
        let meeting = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 10)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings {
            $0.transcriptRetention = .sevenDays
            $0.audioRetention = .thirtyDays
        }
        await coordinator.start()

        coordinator.finishTranscript(meeting.id)
        let finished = await waitUntil { coordinator.record(meeting.id)?.status == .done && coordinator.transcriptPasses[meeting.id] == nil }
        await coordinator.keepTranscripts(.sevenDays)
        let record = try XCTUnwrap(coordinator.record(meeting.id))
        let segments = try await store.savedSegments(of: meeting.id)

        XCTAssertTrue(finished)
        XCTAssertEqual(record.transcriptWrittenAt, clock)
        XCTAssertNil(record.transcriptDeletedAt, "7 days count from Finish Transcript, not from the meeting 10 days ago")
        XCTAssertEqual(segments.map(\.text), [longSentence])
    }

    func testAShorterKeepTranscriptsDeletesOnlyAfterTheConfirm() async throws {
        let recent = try await finishedMeeting(status: .done, endedDaysAgo: 10)
        let old = try await finishedMeeting(status: .done, endedDaysAgo: 40)
        for meeting in [recent, old] {
            try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: meeting.id)
        }
        let coordinator = makeCoordinator()
        await coordinator.start()

        XCTAssertEqual(coordinator.transcriptsToDelete(with: .thirtyDays), 1)
        XCTAssertEqual(coordinator.transcriptsToDelete(with: .ninetyDays), 0)
        XCTAssertEqual(coordinator.transcriptsToDelete(with: .untilDeleted), 0)
        let afterCounts = try await store.savedSegments(of: old.id)
        XCTAssertEqual(afterCounts.map(\.text), ["Old words."], "a count deletes nothing")

        await coordinator.keepTranscripts(.thirtyDays)

        let oldLines = try await store.savedSegments(of: old.id)
        let recentLines = try await store.savedSegments(of: recent.id)
        XCTAssertEqual(coordinator.settings.transcriptRetention, .thirtyDays)
        XCTAssertEqual(oldLines, [])
        XCTAssertNotNil(coordinator.record(old.id)?.transcriptDeletedAt)
        XCTAssertEqual(recentLines.map(\.text), ["Old words."])
        XCTAssertEqual(coordinator.transcriptsToDelete(with: .thirtyDays), 0)
    }

    func testKeepTranscriptsBringsBackTheOldSummaryOfAFailedRegenerate() async throws {
        let meeting = try await finishedMeeting(status: .summaryFailed, endedDaysAgo: 40)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: meeting.id)
        try await store.saveSummary("## Overview\nShip Friday.", for: meeting.id)
        try await store.update(meeting.id) { $0.summaryFailure = .modelError }
        // A Regenerate that could not read the summary before it records a failure with no kind.
        let unreadable = try await finishedMeeting(status: .summaryFailed, endedDaysAgo: 40)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: unreadable.id)
        try await store.saveSummary("## Overview\nShip Friday.", for: unreadable.id)
        let coordinator = makeCoordinator()
        coordinator.updateSettings { $0.transcriptRetention = .thirtyDays }

        await coordinator.start()

        let record = try XCTUnwrap(coordinator.record(meeting.id))
        let summary = try await coordinator.summary(of: meeting.id)
        let transcript = try await coordinator.transcript(of: meeting.id)
        let keptTranscript = try await coordinator.transcript(of: unreadable.id)
        XCTAssertEqual(record.status, .done, "the summary before the failed Regenerate shows again, as Regenerate is off now")
        XCTAssertNil(record.summaryFailure)
        XCTAssertEqual(summary, "## Overview\nShip Friday.")
        XCTAssertEqual(transcript, [])
        XCTAssertEqual(keptTranscript.map(\.text), ["Old words."], "a summary that could not be read is no summary to keep")
        XCTAssertEqual(coordinator.record(unreadable.id)?.status, .summaryFailed)
    }

    func testADeletedTranscriptLeavesNoTextInTheIndexFile() async throws {
        let meeting = try await finishedMeeting(status: .done, endedDaysAgo: 40)
        for position in 0 ..< 100 {
            let start = position * 6 * MeetingAudioFormat.sampleRate
            try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: start, audioEnd: start + 4 * MeetingAudioFormat.sampleRate, text: "Point \(position) of the \(Self.indexMarker) budget review."), to: meeting.id)
        }
        _ = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let indexed = await waitUntil { self.indexFileHolds(Self.indexMarker) == true }

        await coordinator.keepTranscripts(.thirtyDays)
        let wiped = await waitUntil { self.indexFileHolds(Self.indexMarker) == false }

        XCTAssertTrue(indexed)
        XCTAssertTrue(wiped, "the deleted transcript's words leave the index file")
    }

    func testAnEditedWordLeavesTheIndexFile() async throws {
        let meeting = try await transcribedMeeting(releaseLines + [(.you, "We call the project \(Self.indexMarker).")])
        let coordinator = makeCoordinator()
        await coordinator.start()
        /// Nil when the search fails.
        func finds(_ word: String) async -> Bool? {
            try? await coordinator.index.candidates(question: [word], searchWords: [], in: [meeting.id: 0]).isEmpty == false
        }
        let indexed = await waitUntil { await finds(Self.indexMarker) == true }
        let heldBefore = indexFileHolds(Self.indexMarker)
        let line = try await store.savedSegments(of: meeting.id).last

        coordinator.pageOnScreen = meeting.id
        try await coordinator.editTranscript(meeting.id, texts: [try XCTUnwrap(line).id: "We call the project later."], deleteEmpty: true)
        let rewritten = await waitUntil { await finds(Self.indexMarker) == false }
        coordinator.pageOnScreen = nil
        let wiped = await waitUntil { self.indexFileHolds(Self.indexMarker) == false }

        XCTAssertTrue(indexed)
        XCTAssertEqual(heldBefore, true)
        XCTAssertTrue(rewritten)
        XCTAssertTrue(wiped, "the edited word leaves the index file")
    }

    func testAnIndexFileFromAnEarlierVersionLosesItsDeletedTextAtLaunch() async throws {
        try FileManager.default.createDirectory(at: store.rootDirectory, withIntermediateDirectories: true)
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(indexFile.path, &database), SQLITE_OK)
        let earlier = """
        PRAGMA secure_delete = OFF;
        CREATE TABLE meetings (id TEXT PRIMARY KEY, digest TEXT NOT NULL);
        CREATE TABLE lines (
            id INTEGER PRIMARY KEY, meeting TEXT NOT NULL, position INTEGER NOT NULL, segment TEXT NOT NULL,
            track TEXT NOT NULL, start INTEGER NOT NULL, seconds INTEGER NOT NULL, text TEXT NOT NULL, terms TEXT NOT NULL, speaker TEXT
        );
        CREATE INDEX lines_meeting ON lines (meeting, position);
        CREATE VIRTUAL TABLE lines_fts USING fts5(terms, content='lines', content_rowid='id', tokenize='unicode61 remove_diacritics 0');
        CREATE TRIGGER lines_insert AFTER INSERT ON lines BEGIN
            INSERT INTO lines_fts (rowid, terms) VALUES (new.id, new.terms);
        END;
        CREATE TRIGGER lines_delete AFTER DELETE ON lines BEGIN
            INSERT INTO lines_fts (lines_fts, rowid, terms) VALUES ('delete', old.id, old.terms);
        END;
        INSERT INTO lines (meeting, position, segment, track, start, seconds, text, terms) VALUES
            ('gone', 0, 'a', 'you', 0, 0, 'The \(Self.indexMarker) plan.', '\(Self.indexMarker) plan');
        DELETE FROM lines WHERE meeting = 'gone';
        """
        XCTAssertEqual(sqlite3_exec(database, earlier, nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)
        let heldBefore = indexFileHolds(Self.indexMarker)
        let coordinator = makeCoordinator()

        await coordinator.start()
        let cleaned = await waitUntil { self.indexFileHolds(Self.indexMarker) == false }

        XCTAssertEqual(heldBefore, true)
        XCTAssertTrue(cleaned, "the first launch cleans the deleted text that an earlier version left")
    }

    func testTranscribeAgainReplacesTheTranscriptAndKeepsTheNotesAndTheSummary() async throws {
        let meeting = try await finishedMeeting(status: .done, endedDaysAgo: 1)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: meeting.id)
        try await store.saveNotes("Ask legal.", for: meeting.id)
        try await store.saveSummary("## Overview\nShip Friday.", for: meeting.id)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.audioRetention = .sevenDays }
        await coordinator.start()
        let listedBefore = await coordinator.listText(for: meeting.id)

        coordinator.transcribeAgain(meeting.id)
        let asked = coordinator.transcriptPasses[meeting.id]?.kind == .again
        let finished = await waitUntil { coordinator.transcriptPasses[meeting.id] == nil }
        let transcript = try await coordinator.transcript(of: meeting.id)
        let listedAfter = await coordinator.listText(for: meeting.id)
        let notes = try await coordinator.notes(of: meeting.id)
        let summary = try await coordinator.summary(of: meeting.id)
        let summaryRequests = await summaryModel.kinds

        XCTAssertTrue(asked)
        XCTAssertTrue(finished)
        XCTAssertEqual(transcript.map(\.text), [longSentence])
        XCTAssertEqual(listedBefore.transcript, ["Old words."])
        XCTAssertEqual(listedAfter.transcript, [longSentence], "the list and its search show the new transcript")
        XCTAssertEqual(notes, "Ask legal.")
        XCTAssertEqual(summary, "## Overview\nShip Friday.")
        XCTAssertEqual(summaryRequests, [], "Regenerate writes the summary again, not Transcribe Again")
        XCTAssertEqual(coordinator.record(meeting.id)?.status, .done)
    }

    func testNotesTypedJustBeforeTheStopCountForTheSummary() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(silence(3))
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "Ask legal about the pricing copy.", base: "", ended: false)
        await summaryModel.close()

        await coordinator.stop()
        let asked = await waitUntil { await self.summaryModel.waiting }
        let inputs = await summaryModel.inputs
        await summaryModel.open()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }

        XCTAssertTrue(asked, "the notes are enough for a summary")
        XCTAssertTrue(inputs.contains { $0.contains("Ask legal about the pricing copy.") }, "the notes typed just before the stop reach the summary")
        XCTAssertTrue(finished)
    }

    func testAStopThatCannotWriteItsRecordIsSavedAtTheQuit() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        let id = try await stopWithAReadOnlyFolder(coordinator, title: "Budget review")
        let shown = coordinator.record(id)
        let onDiskAtTheStop = try await recordOnDisk(id)

        try makeWritable(id)
        let needsQuitWork = coordinator.needsQuitWork
        await coordinator.prepareForQuit()
        let saved = try await recordOnDisk(id)
        store = MeetingStore(rootDirectory: root.appendingPathComponent("meetings", isDirectory: true))
        let next = makeCoordinator()
        await next.start()

        XCTAssertEqual(shown?.status, .noSpeech)
        XCTAssertNotNil(shown?.endedAt)
        XCTAssertEqual(onDiskAtTheStop?.status, .recording, "the folder took no write")
        XCTAssertNil(onDiskAtTheStop?.endedAt)
        XCTAssertTrue(needsQuitWork)
        XCTAssertEqual(saved?.title, "Budget review")
        XCTAssertEqual(saved?.status, .noSpeech)
        XCTAssertEqual(saved?.endedAt?.timeIntervalSince1970 ?? 0, shown?.endedAt?.timeIntervalSince1970 ?? -1, accuracy: 0.01)
        XCTAssertEqual(next.record(id)?.status, .noSpeech, "the launch finds a finished meeting, not one that a quit stopped")
    }

    func testARecordWriteOfAnotherMeetingSavesAStopThatCouldNotBeWritten() async throws {
        let other = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        let id = try await stopWithAReadOnlyFolder(coordinator, title: "Budget review")

        try makeWritable(id)
        let beforeTheRename = try await recordOnDisk(id)
        try await coordinator.rename(other.id, to: "Release sync, week 2")
        let saved = try await recordOnDisk(id)

        XCTAssertEqual(beforeTheRename?.status, .recording)
        XCTAssertEqual(saved?.status, .noSpeech, "the rename of the other meeting writes this one too")
        XCTAssertNotNil(saved?.endedAt)
        XCTAssertEqual(saved?.title, "Budget review")
    }

    func testARenameAfterAStopThatCouldNotBeWrittenKeepsTheEnd() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        let id = try await stopWithAReadOnlyFolder(coordinator, title: "Budget review")
        var renameFailed = false
        do {
            try await coordinator.rename(id, to: "Budget review draft")
        } catch {
            renameFailed = true
        }

        try makeWritable(id)
        try await coordinator.rename(id, to: "Budget review, final")
        let saved = try await recordOnDisk(id)

        XCTAssertTrue(renameFailed)
        XCTAssertEqual(saved?.title, "Budget review, final")
        XCTAssertEqual(saved?.status, .noSpeech, "the rename starts from the record that memory shows")
        XCTAssertNotNil(saved?.endedAt)
    }

    func testNotesThatCouldNotBeSavedAreSavedAtTheQuit() async throws {
        let meeting = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        await coordinator.start()
        _ = await coordinator.notesDrafts.open(meeting.id)
        try makeReadOnly(meeting.id)
        coordinator.notesDrafts.edit(meeting.id, markdown: "Ask legal about the pricing copy.", base: "", ended: true)
        await coordinator.textSaves.finish(meeting.id)
        let failed = coordinator.textSaves.failure(.notes, of: meeting.id) != nil
        let idle = coordinator.textSaves.isIdle
        let notesAtTheFailure = try await store.savedNotes(of: meeting.id)
        let needsQuitWork = coordinator.needsQuitWork

        try makeWritable(meeting.id)
        await coordinator.prepareForQuit()
        let saved = try await MeetingStore(rootDirectory: root.appendingPathComponent("meetings", isDirectory: true)).savedNotes(of: meeting.id)

        XCTAssertTrue(failed)
        XCTAssertTrue(idle)
        XCTAssertEqual(notesAtTheFailure, "")
        XCTAssertTrue(needsQuitWork, "a failed save alone keeps the quit waiting")
        XCTAssertEqual(saved, "Ask legal about the pricing copy.")
        XCTAssertNil(coordinator.textSaves.failure(.notes, of: meeting.id))
        XCTAssertFalse(coordinator.needsQuitWork)
    }

    func testSummarizeAgainFailsWhenItCannotReadTheTranscriptAndKeepsTheSummary() async throws {
        let meeting = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [])
        let file = store.folder(for: meeting.id).appendingPathComponent("segments.jsonl")
        let coordinator = makeCoordinator()
        await coordinator.start()

        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        coordinator.dictationChanged(active: true)
        let asked = await coordinator.regenerateUnlessEdited(meeting.id, templateID: MeetingTemplate.standUp.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        coordinator.dictationChanged(active: false)
        try await Task.sleep(for: .milliseconds(50))
        let summary = try await coordinator.summary(of: meeting.id)
        let kinds = await summaryModel.kinds

        XCTAssertTrue(asked)
        XCTAssertEqual(coordinator.record(meeting.id)?.status, .summaryFailed)
        XCTAssertEqual(coordinator.record(meeting.id)?.summaryFailure, .transcriptUnreadable)
        XCTAssertEqual(coordinator.record(meeting.id)?.templateID, MeetingTemplate.standUp.id, "Try Again uses the template that was asked for")
        XCTAssertEqual(summary, "## Decisions\n- Ship on Friday", "the saved summary stays")
        XCTAssertEqual(kinds, [], "no model runs, also after the file can be read again")
    }

    func testASummaryRunThatCannotReadTheTranscriptFailsAndKeepsTheSummary() async throws {
        let meeting = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [])
        try await store.saveNotes("We ship on Friday.", for: meeting.id)
        let file = store.folder(for: meeting.id).appendingPathComponent("segments.jsonl")
        let coordinator = makeCoordinator()
        await coordinator.start()

        coordinator.dictationChanged(active: true)
        await coordinator.regenerate(meeting.id)
        let held = coordinator.record(meeting.id)?.status
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        coordinator.dictationChanged(active: false)
        let failed = await waitUntil { coordinator.record(meeting.id)?.status == .summaryFailed }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let summary = try await coordinator.summary(of: meeting.id)
        let kinds = await summaryModel.kinds

        XCTAssertEqual(held, .summarizing, "the summary waits for the dictation")
        XCTAssertTrue(failed)
        XCTAssertEqual(coordinator.record(meeting.id)?.summaryFailure, .transcriptUnreadable)
        XCTAssertEqual(summary, "## Decisions\n- Ship on Friday", "no summary of the notes only replaces it")
        XCTAssertEqual(kinds, [], "no model runs")
        XCTAssertEqual(event("meeting_summarized")?["outcome"], .label("failed"))
        XCTAssertEqual(event("meeting_summarized")?["reason"], .label("transcript_unreadable"))
    }

    func testExportAndSummaryChangesOfATranscriptThatCannotBeReadWriteNothing() async throws {
        let meeting = try await transcribedMeeting()
        let coordinator = makeCoordinator()
        await coordinator.start()
        await coordinator.regenerate(meeting.id)
        let summarized = await waitUntil { coordinator.record(meeting.id)?.status == .done }
        let file = store.folder(for: meeting.id).appendingPathComponent("segments.jsonl")
        let sourceFile = store.folder(for: meeting.id).appendingPathComponent("summary-source.json")
        let source = try Data(contentsOf: sourceFile)
        let exported = root.appendingPathComponent("Release sync.md")
        let record = try XCTUnwrap(coordinator.record(meeting.id))

        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        var exportFailure: Error?
        do {
            try await coordinator.export(record, to: exported)
        } catch {
            exportFailure = error
        }
        let acknowledged = await coordinator.acknowledgeSummaryChanges(meeting.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        XCTAssertTrue(summarized)
        XCTAssertEqual(exportFailure as? MeetingStore.StoreError, .unreadableTranscript)
        XCTAssertFalse(FileManager.default.fileExists(atPath: exported.path), "no export with no transcript")
        XCTAssertNil(acknowledged)
        XCTAssertEqual(try Data(contentsOf: sourceFile), source, "the summary keeps the transcript it was written from")
    }

    func testRegenerateFailsWhenItCannotReadTheNotesAndKeepsTheSummary() async throws {
        let meeting = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [])
        try await store.saveNotes("We ship on Friday.", for: meeting.id)
        let file = store.folder(for: meeting.id).appendingPathComponent("notes.txt")
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        let coordinator = makeCoordinator()
        await coordinator.start()

        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        coordinator.dictationChanged(active: true)
        let asked = await coordinator.regenerateUnlessEdited(meeting.id, templateID: MeetingTemplate.standUp.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        coordinator.dictationChanged(active: false)
        try await Task.sleep(for: .milliseconds(50))
        let summary = try await coordinator.summary(of: meeting.id)
        let kinds = await summaryModel.kinds

        XCTAssertTrue(asked)
        XCTAssertEqual(coordinator.record(meeting.id)?.status, .summaryFailed)
        XCTAssertEqual(coordinator.record(meeting.id)?.summaryFailure, .notesUnreadable)
        XCTAssertEqual(coordinator.record(meeting.id)?.templateID, MeetingTemplate.standUp.id)
        XCTAssertEqual(summary, "## Decisions\n- Ship on Friday", "the saved summary stays")
        XCTAssertEqual(kinds, [], "no model runs, also after the file can be read again")
    }

    func testASummaryRunThatCannotReadTheNotesFailsAndKeepsTheSummary() async throws {
        let meeting = try await transcribedMeeting()
        try await store.saveNotes("We ship on Friday.", for: meeting.id)
        let file = store.folder(for: meeting.id).appendingPathComponent("notes.txt")
        let folder = store.folder(for: meeting.id)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        let coordinator = makeCoordinator()
        await coordinator.start()
        await coordinator.regenerate(meeting.id)
        let summarized = await waitUntil { coordinator.record(meeting.id)?.status == .done }
        let saved = try Data(contentsOf: folder.appendingPathComponent("summary.md"))
        let source = try Data(contentsOf: folder.appendingPathComponent("summary-source.json"))
        let requestsBefore = await summaryModel.kinds.count

        coordinator.dictationChanged(active: true)
        await coordinator.regenerate(meeting.id)
        let held = coordinator.record(meeting.id)?.status
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        coordinator.dictationChanged(active: false)
        let failed = await waitUntil { coordinator.record(meeting.id)?.status == .summaryFailed }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let requestsAfter = await summaryModel.kinds.count

        XCTAssertTrue(summarized)
        XCTAssertEqual(held, .summarizing, "the summary waits for the dictation")
        XCTAssertTrue(failed)
        XCTAssertEqual(coordinator.record(meeting.id)?.summaryFailure, .notesUnreadable)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("summary.md")), saved, "no summary without the notes replaces it")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("summary-source.json")), source, "the summary source stays")
        XCTAssertEqual(requestsAfter, requestsBefore, "no model runs")
        XCTAssertEqual(event("meeting_summarized")?["outcome"], .label("failed"))
        XCTAssertEqual(event("meeting_summarized")?["reason"], .label("notes_unreadable"))
    }

    func testARecordingThatCannotReadItsNotesDoesNotOfferToDeleteIt() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        them.push(tone(2.5, level: 0.5) + silence(0.5))
        try await store.saveNotes("Ask legal.", for: id)
        let file = store.folder(for: id).appendingPathComponent("notes.txt")
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        clock += 120
        await coordinator.stop()
        try await Task.sleep(for: .milliseconds(50))
        let kinds = await summaryModel.kinds

        XCTAssertEqual(coordinator.record(id)?.status, .summaryFailed, "3 words and notes that cannot be read are not \"no speech\"")
        XCTAssertEqual(coordinator.record(id)?.summaryFailure, .notesUnreadable)
        XCTAssertNil(coordinator.record(id)?.transcriptFailure)
        XCTAssertNil(coordinator.callCard, "no offer to delete a meeting whose notes may hold text")
        XCTAssertEqual(kinds, [], "no model runs")
    }

    func testTheSummaryOfAMeetingThatCannotBeReadIsAnErrorOnThePage() async throws {
        let meeting = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [])
        let file = store.folder(for: meeting.id).appendingPathComponent("summary.md")
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        let coordinator = makeCoordinator()
        await coordinator.start()

        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        coordinator.summaryDrafts.open(meeting.id)
        let failed = await waitUntil { coordinator.summaryDrafts.isUnreadable(meeting.id) }
        let failedText = coordinator.summaryDrafts.text(meeting.id)
        coordinator.summaryDrafts.close(meeting.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        coordinator.summaryDrafts.open(meeting.id)
        let read = await waitUntil { coordinator.summaryDrafts.text(meeting.id) != nil }
        let readText = coordinator.summaryDrafts.text(meeting.id)
        let unreadableAfterRead = coordinator.summaryDrafts.isUnreadable(meeting.id)
        coordinator.summaryDrafts.close(meeting.id)

        XCTAssertTrue(failed, "the page shows that the summary cannot be read")
        XCTAssertNil(failedText)
        XCTAssertTrue(read, "the next open reads the summary again")
        XCTAssertEqual(readText, "## Decisions\n- Ship on Friday")
        XCTAssertFalse(unreadableAfterRead)
    }

    func testTranscribeAgainKeepsATranscriptThatCannotBeRead() async throws {
        let meeting = try await finishedMeeting(status: .done, endedDaysAgo: 1)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: meeting.id)
        let file = store.folder(for: meeting.id).appendingPathComponent("segments.jsonl")
        let before = try Data(contentsOf: file)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.audioRetention = .sevenDays }
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()

        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        coordinator.transcribeAgain(meeting.id)
        let finished = await waitUntil { coordinator.transcriptPasses[meeting.id] == nil }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let decodes = await engine.calls

        XCTAssertTrue(finished)
        XCTAssertEqual(notices, [.notTranscribedAgain(meeting.id)])
        XCTAssertEqual(decodes, 0, "Transcribe Again stops before it decodes")
        XCTAssertEqual(try Data(contentsOf: file), before, "a new transcript does not replace lines that it could not read")
    }

    func testAFailedTranscribeAgainKeepsTheTranscript() async throws {
        let meeting = try await finishedMeeting(status: .done, endedDaysAgo: 1)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 40_000, text: "Old words."), to: meeting.id)
        transcriptEngineError = MeetingTranscriptModelError.notDownloaded("Cohere Transcribe 2")
        let coordinator = makeCoordinator()
        coordinator.updateSettings {
            $0.audioRetention = .sevenDays
            $0.transcriptModel = .cohereTranscribe2
        }
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()

        coordinator.transcribeAgain(meeting.id)
        let finished = await waitUntil { coordinator.transcriptPasses[meeting.id] == nil }
        let transcript = try await coordinator.transcript(of: meeting.id)

        XCTAssertTrue(finished)
        XCTAssertEqual(transcript.map(\.text), ["Old words."])
        XCTAssertEqual(notices, [.notTranscribedAgain(meeting.id)])
        XCTAssertTrue(coordinator.audioOnMac.contains(meeting.id), "the audio stays for another try")
    }

    func testFinishTranscriptStopsWhenItCannotReadTheSavedLines() async throws {
        let meeting = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 0)
        try await store.appendSegment(MeetingSegment(id: UUID(), track: .you, audioStart: 0, audioEnd: 3 * MeetingAudioFormat.sampleRate, text: "Old words."), to: meeting.id)
        let file = store.folder(for: meeting.id).appendingPathComponent("segments.jsonl")
        let before = try Data(contentsOf: file)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()

        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        coordinator.finishTranscript(meeting.id)
        let finished = await waitUntil { coordinator.transcriptPasses[meeting.id] == nil }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let decodes = await engine.calls

        XCTAssertTrue(finished)
        XCTAssertEqual(coordinator.record(meeting.id)?.status, .interrupted)
        XCTAssertEqual(coordinator.record(meeting.id)?.transcriptFailure, "Suniye can’t read the transcript.")
        XCTAssertEqual(decodes, 0, "the pass does not decode the saved part again")
        XCTAssertEqual(try Data(contentsOf: file), before, "the saved lines stay as they are")
    }

    func testATranscriptThatCannotBeReadAtTheEndFailsInsteadOfHavingNoSpeech() async throws {
        let meeting = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 0)
        let file = store.folder(for: meeting.id).appendingPathComponent("segments.jsonl")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()

        await engine.close()
        coordinator.finishTranscript(meeting.id)
        let decoding = await waitUntil { await self.engine.waiting }
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        await engine.open()
        let finished = await waitUntil { coordinator.transcriptPasses[meeting.id] == nil }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let saved = try await store.savedSegments(of: meeting.id)

        XCTAssertTrue(decoding)
        XCTAssertTrue(finished)
        XCTAssertEqual(coordinator.record(meeting.id)?.status, .interrupted)
        XCTAssertEqual(coordinator.record(meeting.id)?.transcriptFailure, "Suniye can’t read the transcript.")
        XCTAssertEqual(saved.map(\.text), [longSentence], "the line of the pass stays saved")
    }

    func testAQuitSavesTheRecordingForFinishTranscriptAtTheNextLaunch() async throws {
        let first = makeCoordinator()
        first.speechModelChanged(.parakeetV3)
        try await first.startMeeting(source: .manual)
        let id = try XCTUnwrap(first.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        clock += 3

        await first.stopForQuit()
        let saved = await store.record(id)
        let next = makeCoordinator()
        next.speechModelChanged(.parakeetV3)
        await next.start()
        let atLaunch = next.record(id)?.status
        next.finishTranscript(id)
        let finished = await waitUntil { next.record(id)?.status == .done }

        XCTAssertNil(first.live)
        XCTAssertEqual(saved?.endedAt, saved?.startedAt.addingTimeInterval(3))
        XCTAssertEqual(atLaunch, .notTranscribed, "the next launch shows it with Finish Transcript")
        XCTAssertTrue(finished)
    }

    func testTypedNotesStayInTheSummaryWordForWordAndAnEditedLineBecomesTheUsers() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "## Plan\nWe ship on **Friday** if QA passes.\n\n- Book the room", base: "", ended: true)

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let savedSummary = try await coordinator.summary(of: id)
        let savedSource = await coordinator.summarySource(of: id)
        let summary = try XCTUnwrap(savedSummary)
        let source = try XCTUnwrap(savedSource)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Decisions
        - We ship on Friday if QA passes.
        - Ship on Friday

        ## Notes
        - Book the room
        """, "a typed line goes first in the section that the model picks, and a line that fits none goes under Notes")
        XCTAssertEqual(summary.components(separatedBy: "\n").filter { source.isWritten($0) }, ["The team agreed to ship on Friday.", "- Ship on Friday"])

        let edited = summary.replacingOccurrences(of: "- Ship on Friday\n", with: "- Ship on Friday at noon\n")
        coordinator.summaryDrafts.open(id)
        _ = await waitUntil { coordinator.summaryDrafts.text(id) != nil }
        _ = coordinator.editSummary(id, markdown: edited, base: summary, ended: true)
        coordinator.summaryDrafts.close(id)
        await coordinator.textSaves.finish(id)
        let sourceAfterEdit = await coordinator.summarySource(of: id)

        XCTAssertEqual(sourceAfterEdit, source)
        XCTAssertFalse(source.isWritten("- Ship on Friday at noon"), "an edited line is the user's")
    }

    func testAHostedSummaryKeepsEveryTypedLineWordForWord() async throws {
        await hostedSummaryModel.answerSummary(with: "Release plan\n## Overview\nShip on Friday.\n\n## Decisions\n- we ship on friday, if QA passes")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "We ship on Friday if QA passes.\nBook the room", base: "", ended: true)

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)
        let savedSource = await coordinator.summarySource(of: id)
        let source = try XCTUnwrap(savedSource)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, "## Overview\nShip on Friday.\n\n## Decisions\n- We ship on Friday if QA passes.\n\n## Notes\n- Book the room")
        XCTAssertEqual(source.written, ["Ship on Friday."])
    }

    func testAListLineWithTwoMarksGetsOneAndKeepsItsTaskAndTheTypedLine() async throws {
        await summaryModel.answerItems(part: "Decisions: - - Ship on Friday\n- * Book the room", notes: "")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "\\- - call Lena", base: "", ended: true)
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let general = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(general, """
        ## Overview
        The team agreed to ship on Friday.

        ## Decisions
        - Ship on Friday
        - Book the room

        ## Notes
        - - - call Lena
        """, "an item gets one mark; the typed line \"- - call Lena\" stays word for word after its mark")

        let paragraph = MeetingTemplate(id: "paragraph", name: "Paragraph", sections: "## Summary\nWrite one paragraph about the meeting.")
        let opened = await coordinator.templates.templates()
        try await coordinator.saveTemplates(opened + [paragraph], since: opened)
        await summaryModel.answerSummary(with: """
        Title: Sync fix review
        ## Summary
        - - Lena sends the two job numbers today.
        - * Arjun reads the logs.
        - - [ ] Lena asks IT about single sign on
        - - - call Lena
        """)

        await coordinator.regenerate(id, templateID: paragraph.id)
        let rewritten = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)
        let groups = await coordinator.actionItemGroups(of: coordinator.recordedMeetings)

        XCTAssertTrue(rewritten)
        XCTAssertEqual(summary, """
        ## Summary
        - Lena sends the two job numbers today.
        - Arjun reads the logs.
        - [ ] Lena asks IT about single sign on
        - - - call Lena
        """, "a list line of the reply gets one mark")
        XCTAssertEqual(groups.first?.items.map(\.text), ["Lena asks IT about single sign on"])
    }

    func testActionItemsGetCheckboxesAndRegenerateKeepsTheChecks() async throws {
        await hostedSummaryModel.answerSummary(with: """
        Release plan
        ## Overview
        Ship on Friday.

        ## Action items
        - Marta sends the contract to legal by Thursday.
        - Devraj runs the load test.
        - Femi pings the auditors.
        """)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let written = try await coordinator.summary(of: id)
        let groups = await coordinator.actionItemGroups(of: coordinator.recordedMeetings)

        XCTAssertTrue(finished)
        XCTAssertEqual(written, """
        ## Overview
        Ship on Friday.

        ## Action items
        - [ ] Marta sends the contract to legal by Thursday.
        - [ ] Devraj runs the load test.
        - [ ] Femi pings the auditors.
        """)
        XCTAssertEqual(groups.map(\.meetingID), [id])
        XCTAssertEqual(groups.first?.items.map(\.isDone), [false, false, false])

        let marta = try XCTUnwrap(groups.first?.items.first)
        let checked = await coordinator.setActionItem(id, key: marta.key, done: true, from: .list)
        // The page checks Devraj's item in its editor.
        let listChecked = try await coordinator.summary(of: id)
        let fromList = try XCTUnwrap(listChecked)
        coordinator.summaryDrafts.open(id)
        _ = await waitUntil { coordinator.summaryDrafts.text(id) != nil }
        let clicked = fromList.replacingOccurrences(of: "- [ ] Devraj", with: "- [x] Devraj")
        let isEdit = coordinator.editSummary(id, markdown: clicked, base: fromList, ended: false)
        coordinator.summaryDrafts.close(id)
        await coordinator.textSaves.finish(id)
        let savedChecks = try await coordinator.summary(of: id)
        let savedSource = await coordinator.summarySource(of: id)
        let afterChecks = try XCTUnwrap(savedChecks)
        let source = try XCTUnwrap(savedSource)

        XCTAssertTrue(checked)
        XCTAssertFalse(isEdit)
        XCTAssertTrue(afterChecks.contains("- [x] Marta sends the contract to legal by Thursday."))
        XCTAssertTrue(afterChecks.contains("- [x] Devraj runs the load test."))
        XCTAssertNil(coordinator.record(id)?.summaryEditedAt, "a check is no edit of the summary")
        XCTAssertTrue(source.isWritten("- [x] Marta sends the contract to legal by Thursday."), "a checked line is still the model's")
        XCTAssertEqual(analytics.trackedEvents.filter { $0.name == "meeting_action_item_checked" }.map { $0.props["kind"] }, [.label("list"), .label("summary")])

        await hostedSummaryModel.answerSummary(with: """
        Release plan
        ## Overview
        Ship on Friday.

        ## Action items
        - Marta sends the contract to legal by Thursday
        - Devraj runs the load test of the new queue.
        - Femi pings the auditors.
        """)
        let regenerated = await coordinator.regenerateUnlessEdited(id)
        let rewritten = await waitUntil { coordinator.record(id)?.status == .done }
        let after = try await coordinator.summary(of: id)

        XCTAssertTrue(regenerated)
        XCTAssertTrue(rewritten)
        XCTAssertEqual(after, """
        ## Overview
        Ship on Friday.

        ## Action items
        - [x] Marta sends the contract to legal by Thursday
        - [ ] Devraj runs the load test of the new queue.
        - [ ] Femi pings the auditors.
        """, "the same item keeps its check; a reworded item comes back open")
    }

    func testAListCheckReachesAnOpenSummaryEditor() async throws {
        await hostedSummaryModel.answerSummary(with: "Release plan\n## Overview\nShip on Friday.\n\n## Action items\n- Send the deck\n- Book the room")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        coordinator.summaryDrafts.open(id)
        _ = await waitUntil { coordinator.summaryDrafts.text(id) != nil }
        let opened = try XCTUnwrap(coordinator.summaryDrafts.text(id))

        // The user types in the overview; the save waits for a pause.
        let typed = opened.replacingOccurrences(of: "Ship on Friday.", with: "Ship on Friday at noon.")
        _ = coordinator.editSummary(id, markdown: typed, base: opened, ended: false)
        let keys = MeetingActionItems.items(in: typed).map(\.key)
        let checked = await coordinator.setActionItem(id, key: keys[0], done: true, from: .list)
        // The editor did not show the check yet: its next letter comes on
        // the text before it.
        let more = typed.replacingOccurrences(of: "at noon.", with: "at noon sharp.")
        _ = coordinator.editSummary(id, markdown: more, base: typed, ended: true)
        await coordinator.textSaves.finish(id)
        let saved = try await coordinator.summary(of: id)
        // A paste that changes the words and checks an open item keeps
        // both. Two pasted lines of one new item with two states are done.
        let current = try XCTUnwrap(coordinator.summaryDrafts.text(id))
        let pasted = "## Overview\nShip on Monday.\n\n## Action items\n- ```text\n  - [ ] Example line\n  ```\n- [x] Send the deck\n- [x] Book the room\n- [ ] Call Femi\n- [x] Call Femi"
        _ = coordinator.editSummary(id, markdown: pasted, base: current, ended: true)
        await coordinator.textSaves.finish(id)
        let afterPaste = try await coordinator.summary(of: id)
        // A line that the user changes to the text of an item takes its
        // state.
        let reconciled = try XCTUnwrap(coordinator.summaryDrafts.text(id))
        let renamed = reconciled.replacingOccurrences(of: "- [x] Book the room", with: "- [ ] Call Femi")
        _ = coordinator.editSummary(id, markdown: renamed, base: reconciled, ended: true)
        await coordinator.textSaves.finish(id)
        let afterRename = try await coordinator.summary(of: id)
        // A new line, typed one letter at a time, passes the text of a done
        // item. The editor shows the draft after each letter.
        var shown = try XCTUnwrap(coordinator.summaryDrafts.text(id))
        for typedLine in ["\n- [ ] "] + "Send the deck to Marta".map(String.init) {
            let next = shown + typedLine
            _ = coordinator.editSummary(id, markdown: next, base: shown, ended: false)
            shown = try XCTUnwrap(coordinator.summaryDrafts.text(id))
        }
        _ = coordinator.editSummary(id, markdown: shown, base: shown, ended: true)
        coordinator.summaryDrafts.close(id)
        await coordinator.textSaves.finish(id)
        let afterTyping = try await coordinator.summary(of: id)
        let listed = await coordinator.actionItemGroups(of: coordinator.recordedMeetings).first?.items.map(\.text)

        XCTAssertTrue(finished)
        XCTAssertTrue(checked)
        XCTAssertEqual(saved, "## Overview\nShip on Friday at noon sharp.\n\n## Action items\n- [x] Send the deck\n- [ ] Book the room")
        XCTAssertNotNil(coordinator.record(id)?.summaryEditedAt, "the typed words are an edit")
        XCTAssertEqual(afterPaste, "## Overview\nShip on Monday.\n\n## Action items\n- ```text\n  - [ ] Example line\n  ```\n- [x] Send the deck\n- [x] Book the room\n- [x] Call Femi\n- [x] Call Femi")
        XCTAssertEqual(afterRename, "## Overview\nShip on Monday.\n\n## Action items\n- ```text\n  - [ ] Example line\n  ```\n- [x] Send the deck\n- [x] Call Femi\n- [x] Call Femi\n- [x] Call Femi")
        XCTAssertEqual(listed, ["Send the deck", "Call Femi", "Send the deck to Marta"], "a code block holds no item")
        XCTAssertEqual(afterTyping?.components(separatedBy: "\n").last, "- [ ] Send the deck to Marta")
    }

    func testNumberedActionItemsGetCheckboxesAndKeepTheirNumbers() async throws {
        await hostedSummaryModel.answerSummary(with: """
        Release plan
        ## Action items
        1. Send the deck to Marta.
        2) Book the room.
        """)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let groups = await coordinator.actionItemGroups(of: coordinator.recordedMeetings)
        let deck = try XCTUnwrap(groups.first?.items.first)
        let checked = await coordinator.setActionItem(id, key: deck.key, done: true, from: .list)
        let saved = try await coordinator.summary(of: id)
        let savedSource = await coordinator.summarySource(of: id)
        let source = try XCTUnwrap(savedSource)

        XCTAssertTrue(finished)
        XCTAssertEqual(groups.first?.items.map(\.text), ["Send the deck to Marta.", "Book the room."])
        XCTAssertTrue(checked)
        XCTAssertEqual(saved, """
        ## Action items
        1. [x] Send the deck to Marta.
        2) [ ] Book the room.
        """)
        XCTAssertTrue(source.isWritten("1. [x] Send the deck to Marta."), "a checked line is still the model's")
    }

    func testASummaryFromBeforeTheCheckboxesGetsThemWhenItIsRead() async throws {
        let me = MeetingAttendee(name: "Sam Rivera", email: "sam@example.com", isMe: true)
        let plain = """
        ## Decisions
        - The launch is on Friday.

        ## Action items
        - Sam will write the launch email.
        - Rahul will update the pricing page.
        """
        let old = try await summarizedMeeting(plain, attendees: [me, MeetingAttendee(name: "Rahul Nair", email: "rahul@acme.co.uk", isMe: false)])
        let edited = try await transcribedMeeting(daysAgo: 1)
        try await store.saveSummary("## Action items\n- [ ] Book the room.\n- It has a projector.", for: edited.id)
        let coordinator = makeCoordinator()
        await coordinator.start()

        let mine = try await openWork("What are my open tasks?", in: coordinator)
        let listed = await coordinator.actionItemGroups(of: coordinator.recordedMeetings)
        coordinator.summaryDrafts.open(old.id)
        _ = await waitUntil { coordinator.summaryDrafts.text(old.id) != nil }
        let page = coordinator.summaryDrafts.text(old.id)
        let file = store.folder(for: old.id).appendingPathComponent("summary.md")
        let read = try String(contentsOf: file, encoding: .utf8)
        let email = try XCTUnwrap(mine.list.rows.first)
        let checked = await coordinator.setActionItem(old.id, key: email.row.item.key, done: true, from: .ask)
        let saved = try String(contentsOf: file, encoding: .utf8)

        XCTAssertEqual(mine.list.rows.map(\.row.item.text), ["Sam will write the launch email."])
        XCTAssertEqual(listed.map { $0.items.map(\.text) }, [
            ["Sam will write the launch email.", "Rahul will update the pricing page."],
            ["Book the room."],
        ], "a summary that has a checkbox stays as it is")
        XCTAssertEqual(page, """
        ## Decisions
        - The launch is on Friday.

        ## Action items
        - [ ] Sam will write the launch email.
        - [ ] Rahul will update the pricing page.
        """)
        XCTAssertEqual(read, plain, "reading writes no file")
        XCTAssertTrue(checked)
        XCTAssertEqual(saved, page?.replacingOccurrences(of: "[ ] Sam", with: "[x] Sam"))
        XCTAssertNil(coordinator.record(old.id)?.summaryEditedAt, "a check is no edit of the summary")
    }

    func testAPageCloseSavesASummaryWhoseSaveFailed() async throws {
        await hostedSummaryModel.answerSummary(with: "Release plan\n## Overview\nShip on Friday.")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        coordinator.summaryDrafts.open(id)
        _ = await waitUntil { coordinator.summaryDrafts.text(id) != nil }
        let opened = try XCTUnwrap(coordinator.summaryDrafts.text(id))
        // A folder in the place of summary.md: no write of it works.
        let file = root.appendingPathComponent("meetings/\(id.uuidString)/summary.md")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let typed = opened.replacingOccurrences(of: "Ship on Friday.", with: "Ship on Monday.")
        _ = coordinator.editSummary(id, markdown: typed, base: opened, ended: true)
        await coordinator.textSaves.finish(id)
        let unsavedAfterTheFailure = coordinator.summaryDrafts.hasUnsavedText

        try FileManager.default.removeItem(at: file)
        coordinator.summaryDrafts.close(id)
        await coordinator.textSaves.finish(id)
        let saved = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertTrue(unsavedAfterTheFailure, "a quit saves the text first")
        XCTAssertEqual(saved, typed)
        XCTAssertFalse(coordinator.summaryDrafts.hasUnsavedText)
    }

    func testAFailedSummarySaveKeepsTheTextAndAnUnreadableSummaryIsNotReplaced() async throws {
        await hostedSummaryModel.answerSummary(with: "Release plan\n## Overview\nShip on Friday.\n\n## Action items\n- Send the deck\n- Book the room")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        coordinator.summaryDrafts.open(id)
        _ = await waitUntil { coordinator.summaryDrafts.text(id) != nil }
        let opened = try XCTUnwrap(coordinator.summaryDrafts.text(id))
        // A folder in the place of summary.md: no write and no read of it works.
        let file = root.appendingPathComponent("meetings/\(id.uuidString)/summary.md")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        let typed = opened.replacingOccurrences(of: "Ship on Friday.", with: "Ship on Monday.")
        _ = coordinator.editSummary(id, markdown: typed, base: opened, ended: true)
        let clicked = typed.replacingOccurrences(of: "- [ ] Send the deck", with: "- [x] Send the deck")
        _ = coordinator.editSummary(id, markdown: clicked, base: typed, ended: true)
        coordinator.summaryDrafts.close(id)
        await coordinator.textSaves.finish(id)
        let listCheck = await coordinator.setActionItem(id, key: "book the room", done: true, from: .list)
        let regeneratedWithoutAsking = await coordinator.regenerateUnlessEdited(id)
        coordinator.summaryDrafts.open(id)
        let reopened = coordinator.summaryDrafts.text(id)
        coordinator.summaryDrafts.close(id)

        XCTAssertTrue(finished)
        XCTAssertFalse(listCheck, "the check is not saved")
        XCTAssertFalse(regeneratedWithoutAsking, "text that is not on disk is an edit")
        XCTAssertEqual(reopened, clicked, "the page keeps the text that is not saved, without the failed list check")

        // The disk works again: a list check of the item that the editor
        // checked saves the draft.
        try FileManager.default.removeItem(at: file)
        try opened.write(to: file, atomically: true, encoding: .utf8)
        let retried = await coordinator.setActionItem(id, key: "send the deck", done: true, from: .list)
        let saved = try await coordinator.summary(of: id)

        XCTAssertTrue(retried)
        XCTAssertEqual(saved, clicked)

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        await coordinator.regenerate(id)
        let failed = await waitUntil { coordinator.record(id)?.status == .summaryFailed }
        var isFolder: ObjCBool = false

        XCTAssertTrue(failed, "a summary that cannot be read is not replaced")
        XCTAssertNil(coordinator.record(id)?.summaryFailure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder) && isFolder.boolValue)
    }

    func testAnActionItemAddedToRemindersFollowsTheReminder() async throws {
        let meeting = try await transcribedMeeting()
        let id = meeting.id
        try await store.saveSummary("## Action items\n- [ ] Send the deck to Arjun.\n- [ ] Book the room", for: id)
        let file = root.appendingPathComponent("meetings/\(id.uuidString)/summary.md")
        let coordinator = makeCoordinator()
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()
        let deck = "send the deck to arjun"
        let isLinked = { coordinator.reminderSync.isLinked(id, key: deck) }
        let summary = { (try? await self.store.savedSummary(of: id)) ?? "" }

        // Two quick clicks on one item.
        async let firstClick = coordinator.reminderSync.add(id, key: deck)
        async let secondClick = coordinator.reminderSync.add(id, key: deck)
        let clicks = await [firstClick, secondClick]

        XCTAssertEqual(clicks.filter { if case .added = $0 { true } else { false } }.count, 2)
        XCTAssertEqual(reminders.access, .granted)
        XCTAssertEqual(reminders.ids.count, 1, "one reminder for both clicks")
        let reminderID = try XCTUnwrap(reminders.ids.first)
        let added = try XCTUnwrap(reminders.reminders[reminderID])
        XCTAssertEqual(added.title, "Send the deck to Arjun.")
        XCTAssertTrue(added.notes.hasPrefix("From “Release sync”, "), added.notes)
        XCTAssertFalse(added.isDone)
        XCTAssertEqual(notices, [.addedToReminders])
        XCTAssertTrue(isLinked())

        // Completed on the phone.
        reminders.complete(reminderID, true)
        let checked = await waitUntil { await summary().contains("- [x] Send the deck to Arjun.") }
        let bookTheRoom = await summary()
        XCTAssertTrue(checked)
        XCTAssertTrue(bookTheRoom.contains("- [ ] Book the room"), "the other item stays open")

        // Unchecked in Suniye.
        let unchecked = await coordinator.setActionItem(id, key: deck, done: false, from: .list)
        let reopened = await waitUntil { self.reminders.reminders[reminderID]?.isDone == false }
        XCTAssertTrue(unchecked)
        XCTAssertTrue(reopened)

        // Reminders cannot be read: the link stays, and the item does not change.
        reminders.failsReads = true
        let readsBefore = reminders.reads
        reminders.complete(reminderID, true)
        let read = await waitUntil { self.reminders.reads > readsBefore }
        let afterFailedRead = await summary()
        XCTAssertTrue(read)
        XCTAssertTrue(isLinked())
        XCTAssertTrue(afterFailedRead.contains("- [ ] Send the deck to Arjun."))

        // The reads work again: the next sync checks the item.
        reminders.failsReads = false
        reminders.change()
        let checkedAgain = await waitUntil { await summary().contains("- [x] Send the deck to Arjun.") }
        XCTAssertTrue(checkedAgain)

        // A summary that cannot be read skips the sync, and the link stays.
        _ = await waitUntil { coordinator.summaryDrafts.text(id) == nil }
        // The sync run that the saved check requested ends.
        try await Task.sleep(for: .milliseconds(100))
        let saved = await summary()
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let readsWithFolder = reminders.reads
        reminders.change()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(reminders.reads, readsWithFolder, "no read without a summary")
        XCTAssertTrue(isLinked())

        // The next launch reads the link; a reminder that the user deletes
        // loses its link, and the item keeps its check.
        try FileManager.default.removeItem(at: file)
        try saved.write(to: file, atomically: true, encoding: .utf8)
        let relaunched = makeCoordinator()
        await relaunched.start()
        XCTAssertTrue(relaunched.reminderSync.isLinked(id, key: deck))
        reminders.delete(reminderID)
        let linksFile = root.appendingPathComponent("meetings/\(id.uuidString)/reminders.json")
        let unlinked = await waitUntil {
            !relaunched.reminderSync.isLinked(id, key: deck) && !FileManager.default.fileExists(atPath: linksFile.path)
        }
        let afterDelete = await summary()
        XCTAssertTrue(unlinked, "the link goes from memory and from disk")
        XCTAssertTrue(afterDelete.contains("- [x] Send the deck to Arjun."), "the item keeps its check")
    }

    func testAMeetingInTheTrashSyncsItsRemindersAfterItsRestore() async throws {
        let meeting = try await transcribedMeeting()
        let id = meeting.id
        try await store.saveSummary("## Action items\n- [ ] Send the deck to Arjun.", for: id)
        let coordinator = makeCoordinator()
        await coordinator.start()
        let deck = "send the deck to arjun"
        let added = await coordinator.reminderSync.add(id, key: deck)
        let reminderID = try XCTUnwrap(reminders.ids.first)
        try await coordinator.moveToTrash(id)

        // The app starts again while the meeting is in the Trash, and the
        // phone completes the reminder.
        let relaunched = makeCoordinator()
        await relaunched.start()
        let reads = reminders.reads
        reminders.complete(reminderID, true)
        try await Task.sleep(for: .milliseconds(100))
        let inTrash = try await store.savedSummary(of: id)

        guard case .added = added else { return XCTFail("the reminder is not added") }
        XCTAssertEqual(relaunched.trashed.map(\.id), [id])
        XCTAssertEqual(reminders.reads, reads, "no sync of a meeting in the Trash")
        XCTAssertEqual(inTrash, "## Action items\n- [ ] Send the deck to Arjun.")

        try await relaunched.restore(id)
        let checked = await waitUntil { (try? await self.store.savedSummary(of: id)) == "## Action items\n- [x] Send the deck to Arjun." }
        XCTAssertTrue(checked, "the restore syncs the item with its reminder")
        XCTAssertTrue(relaunched.reminderSync.isLinked(id, key: deck))
    }

    func testATemplatePickedWhileTheMeetingRecordsWritesItsSummary() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))

        await coordinator.useTemplate(MeetingTemplate.standUp.id, for: id)
        let pickedWhileRecording = coordinator.record(id)?.templateID
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertEqual(pickedWhileRecording, MeetingTemplate.standUp.id)
        XCTAssertTrue(finished)
        XCTAssertEqual(coordinator.record(id)?.templateID, MeetingTemplate.standUp.id, "the stop keeps the pick")
        XCTAssertEqual(summary, "## Done\n- Shipped the beta", "the Stand-up sections")
        XCTAssertEqual(coordinator.settings.templateID, MeetingTemplate.automaticID, "an Automatic default stays")

        coordinator.updateSettings { $0.templateID = MeetingTemplate.general.id }
        await coordinator.regenerate(id, templateID: MeetingTemplate.oneOnOne.id)
        XCTAssertEqual(coordinator.settings.templateID, MeetingTemplate.oneOnOne.id, "the pick becomes a template default")
    }

    func testANoticeShowsWhenTheNotesOrTheTranscriptChangeAfterTheSummary() async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "Book the room", base: "", ended: true)
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        /// The notice of the page, from the notes and the transcript that it shows.
        func notice() async throws -> String? {
            let source = await coordinator.summarySource(of: id)
            let transcript = try await coordinator.transcript(of: id)
            return source?.changes(notes: coordinator.notesDrafts.texts[id] ?? "", transcript: transcript).message
        }

        let afterSummary = try await notice()
        coordinator.notesDrafts.edit(id, markdown: "Book the big room", base: "Book the room", ended: true)
        let afterNotesEdit = try await notice()
        let lines = try await coordinator.transcript(of: id)
        let line = try XCTUnwrap(lines.first)
        try await coordinator.editTranscript(id, texts: [line.id: "Ship it on Monday."], deleteEmpty: true)
        let afterTranscriptEdit = try await notice()
        let acknowledged = await coordinator.acknowledgeSummaryChanges(id)
        let afterDismiss = try await notice()
        try await coordinator.editTranscript(id, texts: [line.id: "Ship it on Tuesday."], deleteEmpty: true)
        let afterSecondEdit = try await notice()
        let regenerated = await coordinator.regenerateUnlessEdited(id)
        let rewritten = await waitUntil { coordinator.record(id)?.status == .done }
        let afterRegenerate = try await notice()

        XCTAssertTrue(finished)
        XCTAssertNil(afterSummary)
        XCTAssertEqual(afterNotesEdit, "Your notes changed after this summary.")
        XCTAssertEqual(afterTranscriptEdit, "Your notes and the transcript changed after this summary.")
        XCTAssertNotNil(acknowledged)
        XCTAssertNil(afterDismiss, "the close button keeps the summary as it is")
        XCTAssertEqual(afterSecondEdit, "The transcript changed after this summary.")
        XCTAssertTrue(regenerated)
        XCTAssertTrue(rewritten)
        XCTAssertNil(afterRegenerate)
    }

    func testAWrittenSummaryLineFindsTheTranscriptLinesThatShareItsWords() async throws {
        engine = WordEngine(words: [
            0.3: longSentence,
            0.4: "We ship the release on Friday.",
            0.6: "Friday is too late to ship.",
            0.7: "Lunch is at noon.",
        ])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        for level: Float in [0.3, 0.4, 0.6, 0.7] {
            you.push(tone(2.5, level: level) + silence(3.5))
        }

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)
        let matches = await coordinator.matchingLines(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, "## Overview\nThe team agreed to ship on Friday.\n\n## Decisions\n- Ship on Friday")
        XCTAssertEqual(matches.mapValues { $0.map(\.text) }, [
            "The team agreed to ship on Friday.": ["We ship the release on Friday.", "Friday is too late to ship."],
            "Ship on Friday": ["We ship the release on Friday.", "Friday is too late to ship."],
        ], "the lines that share its words, in time order")
    }

    func testOpenQuestionsKeepOnlyItemsThatATranscriptLineAsks() async throws {
        engine = WordEngine(words: [
            0.3: longSentence,
            0.4: "Can we get the staging keys before the demo?",
            0.5: "The weather this week has been kind of strange. Can everyone hear me?",
            0.6: "We still do not know if the Osaka office needs its own instance.",
            0.7: "The release notes are ready.",
            0.8: "Are the release notes ready?",
            0.9: "Do we give the release to everyone, or Coolair first?",
            1.0: "And me, I will decide the rollout, Coolair first or everyone, next week.",
        ])
        await summaryModel.answerItems(
            part: "Open questions: Can we get the staging keys before the demo?; What is the weather this week like?; Does the Osaka office need its own instance?; We still do not know if the Osaka office needs its own instance; Who books the venue?; Are the release notes ready?; Whether the rollout is Coolair first or everyone",
            notes: "Open questions: Who signs off on the Tallinn lease?"
        )
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "Who signs off on the Tallinn lease?", base: "", ended: true)
        for level: Float in [0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0] {
            you.push(tone(2.5, level: level) + silence(3.5))
        }

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Open questions
        - Who signs off on the Tallinn lease?
        - Can we get the staging keys before the demo?
        - Does the Osaka office need its own instance?
        - We still do not know if the Osaka office needs its own instance
        - Are the release notes ready?
        """, "a typed line stays; another item needs a transcript sentence that asks it, with a \"?\" or as \"do not know if\"; a remark with more of its words decides")
    }

    func testAnOpenQuestionThatAnotherQuestionSharesSomeWordsOfIsNoItem() async throws {
        engine = WordEngine(words: [
            0.3: longSentence,
            0.4: "The Berlin rollout is scheduled for Friday.",
            0.5: "Who owns the Berlin rollout?",
            0.6: "Maya owns it.",
            0.7: "The budget review moves to Thursday. Marketing sent the new banner. Lunch is at noon today.",
            0.8: "We will ship the app whether or not legal approves.",
            0.9: "We do not know whether or not the vendor renews the contract.",
        ])
        await summaryModel.answerItems(part: "Open questions: Is the Berlin rollout scheduled for Friday?; Who owns the Berlin rollout?; Will we ship the app?; Will the vendor renew the contract?", notes: "")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        for level: Float in [0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9] {
            you.push(tone(2.5, level: level) + silence(3.5))
        }

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Open questions
        - Who owns the Berlin rollout?
        - Will the vendor renew the contract?
        """, "the sentence with the most words of the item states the date, and \"whether or not\" settles the ship but not after \"know\"; a question with fewer of the words does not make an item open")
    }

    func testAnOpenQuestionStaysWhenMoreThanThreeLinesShareItsWordsEqually() async throws {
        engine = WordEngine(words: [
            0.3: longSentence,
            0.4: "The Berlin rollout owner is missing from the sheet.",
            0.5: "The Berlin rollout owner needs access.",
            0.6: "The Berlin rollout owner should join us.",
            0.7: "Who is the Berlin rollout owner?",
            0.8: "The budget review moves to Thursday. Marketing sent the new banner. Lunch is at noon today. The printer on the second floor works again.",
        ])
        await summaryModel.answerItems(part: "Open questions: Who is the Berlin rollout owner?", notes: "")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        for level: Float in [0.3, 0.4, 0.5, 0.6, 0.7, 0.8] {
            you.push(tone(2.5, level: level) + silence(3.5))
        }

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Open questions
        - Who is the Berlin rollout owner?
        """, "the line that asks it shares as many words as three remarks before it")
    }

    func testTheOverviewParagraphDropsItsHeadingWord() async throws {
        await summaryModel.answerOverview(with: "Title: Release plan\n\nOverview The team agreed that the\nSummary page ships on Friday.\n\nDecisions Ship on Friday.")
        let (coordinator, id) = try await summarizedMeeting()
        let summary = try await coordinator.summary(of: id)

        XCTAssertEqual(summary, "## Overview\nThe team agreed that the Summary page ships on Friday.\n\n## Decisions\n- Ship on Friday", "a model told to write no headings keeps the heading word on the line; a later line keeps its first word")
    }

    func testAParagraphThatStartsWithTheOtherParagraphNameKeepsIt() async throws {
        await summaryModel.answerOverview(with: "Title: Release plan\n\nSummary API changes ship on Friday.")
        let (coordinator, id) = try await summarizedMeeting()
        let summary = try await coordinator.summary(of: id)

        XCTAssertEqual(summary, "## Overview\nSummary API changes ship on Friday.\n\n## Decisions\n- Ship on Friday", "the template names the paragraph Overview, so Summary is a word of the paragraph")
    }

    func testAFailedTitleRequestKeepsTheItemsOfTheSummary() async throws {
        await summaryModel.failOverview(with: .truncated)
        let (coordinator, id) = try await summarizedMeeting()
        let summary = try await coordinator.summary(of: id)
        let kinds = await summaryModel.kinds
        let inputs = await summaryModel.inputs
        let overview = try XCTUnwrap(zip(kinds, inputs).first { $0.0 == .overview }?.1)

        XCTAssertEqual(summary, "## Decisions\n- Ship on Friday", "the items stay; the summary has no title and no paragraph")
        XCTAssertEqual(coordinator.record(id)?.titleSource, .placeholder)
        XCTAssertTrue(overview.contains("- Under Overview, write two or three sentences"), "the request keeps the template's guide for the paragraph")
        XCTAssertFalse(overview.contains("## Action items"), "with the whole template, a model writes the whole summary again")

        let customer = MeetingTemplate(id: "customer", name: "Customer", sections: """
        ## Summary
        One sentence for the customer.
        ## Decisions
        Under Summary, name the customer.
        Under Summary of decisions, list each decision.
        """)
        let opened = await coordinator.templates.templates()
        try await coordinator.saveTemplates(opened + [customer], since: opened)
        await coordinator.regenerate(id, templateID: customer.id)
        let rewritten = await waitUntil { coordinator.record(id)?.status == .done }
        let customerInputs = await summaryModel.inputs
        let customerKinds = await summaryModel.kinds
        let customerOverview = try XCTUnwrap(Array(zip(customerKinds, customerInputs)).last { $0.0 == .overview }?.1)

        XCTAssertTrue(rewritten)
        XCTAssertTrue(customerOverview.contains("- One sentence for the customer.\n- Under Summary, name the customer."), "the lines under the paragraph heading, then its Under line")
        XCTAssertFalse(customerOverview.contains("Summary of decisions"), "a line about another name is no guide")
    }

    /// A one-line meeting whose summary is done.
    private func summarizedMeeting() async throws -> (MeetingCoordinator, UUID) {
        engine = WordEngine(words: [0.3: longSentence])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(3.5))

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        XCTAssertTrue(finished, "the summary is written, not failed")
        return (coordinator, id)
    }

    func testAPartLabelThatTheModelCopiesIsNoItem() async throws {
        engine = WordEngine(words: [0.3: longSentence])
        await summaryModel.answerItems(part: "Dates and numbers: March 14; 1 of 1; 1 of 1 vendors agreed; 1 of 1: Transcript part reference; 1 of 1: Berlin migration completed on Friday; 1 of 2: the Berlin launch moved; 1 of 1 phones: 40 units; 1 of 1: No dates were mentioned; 1 of 1:", notes: "")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(3.5))

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Dates and numbers
        - March 14
        - 1 of 1 vendors agreed
        - Berlin migration completed on Friday
        - 1 of 2: the Berlin launch moved
        - 1 of 1 phones: 40 units
        """, "the request names its only part \"1 of 1\"; that name goes, and so does an item with nothing, only words for the request or only empty words after it; \"1 of 1 vendors agreed\", \"1 of 2: ...\" and \"1 of 1 phones: ...\" stay")
    }

    func testAnItemThatSaysASectionHasNothingIsNoItem() async throws {
        await summaryModel.answerItems(part: """
        Decisions: No decisions or tasks were made.; No decision about the budget yet; No decision on the dates; No explicit decisions were made in this part of the transcript.; No decision was made, but the team meets on Monday; There is no explicit decision made in this part.; No agreements were explicitly stated.; No agreement was reached on recording all meetings; No decisions other than moving the launch to May.; Beyond the launch date, the team agreed to hire two engineers.; No further meetings.; No future meetings.; No future meeting.; No deadline for the follow-up.; No further discussion.; There is no follow-up meeting.; No date specified for the next meeting.; No decisions were made in this meeting.
        Action items: No tasks were assigned.; None: none; No action items were specified in this conversation.; No specific tasks were established in the discussion.; No specific action items were assigned in this part of the transcript, other than ongoing work.; No tasks were assigned in this part of the transcript, except Priya will send the signed contract to legal tomorrow.; No specific action items were assigned with deadlines in this section.
        Dates and numbers: no; No blockers or concerns were raised.; No dates/numbers were mentioned.
        """, notes: "")
        let (coordinator, id) = try await summarizedMeeting()

        let summary = try await coordinator.summary(of: id)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Decisions
        - No decision about the budget yet
        - No decision on the dates
        - No decision was made, but the team meets on Monday
        - No agreement was reached on recording all meetings
        - No decisions other than moving the launch to May.
        - Beyond the launch date, the team agreed to hire two engineers.
        - No further meetings.
        - No future meetings.
        - No future meeting.
        - No deadline for the follow-up.
        - No further discussion.
        - There is no follow-up meeting.
        - No date specified for the next meeting.

        ## Action items
        - [ ] No action items were specified in this conversation.
        - [ ] No specific tasks were established in the discussion.
        - [ ] No specific action items were assigned in this part of the transcript, other than ongoing work.
        - [ ] No tasks were assigned in this part of the transcript, except Priya will send the signed contract to legal tomorrow.
        - [ ] No specific action items were assigned with deadlines in this section.
        """, "an item of empty words goes with its section, also after \"There is\"; an item with a fact stays, also after \"other than\" or \"except\"; \"meetings\", \"future\", \"deadline\", \"discussion\" and \"meeting\" not after \"this\" or \"the\" can be a decision")
    }

    func testATaskShowsOnceOnlyWhenAnEarlierTaskHasItsWordsInOrder() async throws {
        await summaryModel.answerItems(part: """
        Action items: Maya will inspect building B; Maya will inspect building C; Maya will inspect building B; Maya will transfer funds from London to Berlin; Maya will transfer funds from Berlin to London; Arjun will check with Jo about moving the network call and let them know today; Arjun will check with Jo about moving the network call
        """, notes: "")
        let (coordinator, id) = try await summarizedMeeting()

        let summary = try await coordinator.summary(of: id)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Action items
        - [ ] Maya will inspect building B
        - [ ] Maya will inspect building C
        - [ ] Maya will transfer funds from London to Berlin
        - [ ] Maya will transfer funds from Berlin to London
        - [ ] Arjun will check with Jo about moving the network call and let them know today
        - [ ] Arjun will check with Jo about moving the network call
        """, "only a task with the same words in the same order goes")
    }

    func testAHostedSummaryLeavesOutAnItemThatSaysASectionHasNothing() async throws {
        await hostedSummaryModel.answerSummary(with: """
        Release plan
        ## Overview
        Ship on Friday.

        ## Decisions
        - Nothing was decided.
        - No decision on the dates

        ## Action items
        1. No tasks were assigned.
        - [ ] No questions were asked.
        """)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        you.push(tone(2.5, level: 0.3) + silence(0.5))

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, "## Overview\nShip on Friday.\n\n## Decisions\n- No decision on the dates", "a numbered item and a task line of empty words go too")
    }

    func testTheSpeakerLabelsOfACallBecomeYouAndThemInTheSummary() async throws {
        await summaryModel.answerItems(part: """
        Decisions: Them's draft is the base; The plan is: Them will host the demo; The task was assigned to: Them has to send the deck; User: no specific decisions were made in this segment
        Action items: Them: send the deck by Friday; You to review the copy; Book the room for You and Them; Them will let You and Them make a call; Let Them know about the change; They will send the deck by Friday
        Dates and numbers: User research on Monday
        Open questions: none
        """, notes: "Action items: Call Them on Monday")
        await summaryModel.answerOverview(with: "Title: Deck review with Them\nThem agreed to ship on Friday after You asked.")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        push(you: tone(2.5, level: 0.3) + silence(3.5), them: silence(3) + tone(2.5, level: 0.5) + silence(0.5))
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "Call Them on Monday", base: "", ended: true)

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        // The page shows the summary draft, and Copy Summary copies it.
        coordinator.summaryDrafts.open(id)
        let read = await waitUntil { coordinator.summaryDrafts.text(id) != nil }
        let groups = await coordinator.actionItemGroups(of: coordinator.recordedMeetings)
        let deck = try XCTUnwrap(groups.first?.items.first { $0.text.contains("deck") })
        let added = await coordinator.reminderSync.add(id, key: deck.key)

        XCTAssertTrue(finished)
        XCTAssertTrue(read)
        XCTAssertEqual(coordinator.record(id)?.title, "Deck review with them")
        XCTAssertEqual(coordinator.summaryDrafts.text(id), """
        ## Overview
        They agreed to ship on Friday after you asked.

        ## Decisions
        - Their draft is the base
        - The plan is: they will host the demo
        - The task was assigned to: they have to send the deck

        ## Action items
        - [ ] Call Them on Monday
        - [ ] They will send the deck by Friday
        - [ ] You will review the copy
        - [ ] Book the room for you and them
        - [ ] They will let you and them make a call
        - [ ] Let them know about the change

        ## Dates and numbers
        - User research on Monday
        """, "a typed line keeps its words, and the two deck tasks are one")
        guard case .added = added else { return XCTFail("not added: \(added)") }
        XCTAssertEqual(reminders.reminders.values.map(\.title), ["They will send the deck by Friday"])
    }

    func testAnOpenQuestionCanGoOnIntoTheNextSegmentOfItsTurn() async throws {
        engine = WordEngine(words: [
            0.3: longSentence,
            0.4: "Who will own the production database migration",
            0.5: "tomorrow?",
        ])
        await summaryModel.answerItems(part: "Open questions: Who will own the production database migration tomorrow?", notes: "")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        for level: Float in [0.3, 0.4, 0.5] {
            you.push(tone(2.5, level: level) + silence(3.5))
        }

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, """
        ## Overview
        The team agreed to ship on Friday.

        ## Open questions
        - Who will own the production database migration tomorrow?
        """, "the question of a turn is one sentence, also over two segments")
    }

    func testACutPartReplyKeepsItsCompleteItemsAndOneWithNoItemFails() async throws {
        let kept = try await transcribedMeeting(Self.longTalk(400))
        let empty = try await transcribedMeeting(Self.longTalk(400))
        let coordinator = makeCoordinator()
        await coordinator.start()

        await summaryModel.cutPart(2, after: "Decisions:\nKeep the old pricing\n")
        await coordinator.regenerate(kept.id)
        let summarized = await waitUntil { coordinator.record(kept.id)?.status == .done }
        let summary = try await coordinator.summary(of: kept.id)
        let parts = await summaryModel.kinds.compactMap { kind -> Int? in
            guard case let .part(_, count) = kind else { return nil }
            return count
        }
        await summaryModel.cutPart(2, after: "Decisions:\nNo decisions were made.\nOpen questions: What is the weather like this week?\nAction items:\nFemi wi")
        await coordinator.regenerate(empty.id)
        let failed = await waitUntil { coordinator.record(empty.id)?.status == .summaryFailed }

        XCTAssertGreaterThan(parts.max() ?? 0, 2, "the meeting has a part after the cut one")
        XCTAssertTrue(summarized)
        XCTAssertEqual(summary, "## Overview\nThe team agreed to ship on Friday.\n\n## Decisions\n- Ship on Friday\n- Keep the old pricing", "a line that the cut ends right after stays")
        XCTAssertTrue(failed)
        XCTAssertEqual(coordinator.record(empty.id)?.summaryFailure, .truncated, "the cut line goes, and a cut reply with no item left after the question check fails, also when other parts gave items")
    }

    func testACutFactLineEndsOnlyAtALineBreak() async throws {
        summaryModel = GatedSummaryModel(listsFactsByLine: true)
        let meeting = try await transcribedMeeting((1 ... 400).map { number in
            (MeetingTrack.them, "Point \(number). We checked the release plan with the support team and agreed to send the notes on Friday.")
        })
        let coordinator = makeCoordinator()
        await coordinator.start()

        await summaryModel.cutPart(2, after: "Decisions: Launch Friday; only if QA appro")
        await coordinator.regenerate(meeting.id)
        let failed = await waitUntil { coordinator.record(meeting.id)?.status == .summaryFailed }

        XCTAssertTrue(failed)
        XCTAssertEqual(coordinator.record(meeting.id)?.summaryFailure, .truncated, "a \";\" does not end a fact line, so \"Launch Friday\" does not stand without its condition")
    }

    func testAPartInAnotherLanguageGetsItemsOnOneLineAlsoInAnEnglishCall() async throws {
        summaryModel = GatedSummaryModel(listsFactsByLine: true)
        let english = (1 ... 220).map { number in
            (MeetingTrack.them, "Point \(number). We checked the release plan with the support team and agreed to send the notes on Friday.")
        }
        let spanish = (1 ... 180).map { number in
            (MeetingTrack.them, "Punto \(number). Revisamos el presupuesto del proyecto y acordamos los próximos pasos con el equipo de ventas.")
        }
        let meeting = try await transcribedMeeting(english + spanish)
        let coordinator = makeCoordinator()
        await coordinator.start()

        await coordinator.regenerate(meeting.id)
        let summarized = await waitUntil { coordinator.record(meeting.id)?.status == .done }
        let parts = zip(await summaryModel.kinds, await summaryModel.inputs).filter { if case .part = $0.0 { true } else { false } }.map(\.1)

        XCTAssertTrue(summarized)
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertTrue(parts.first?.contains("each on its own line after one of these labels") == true, "an English part gets fact lines")
        XCTAssertTrue(parts.last?.contains("Fill in these lines from this part of the meeting") == true, "a Spanish part gets the items on one line, though the call is mostly English")
    }

    func testOpenQuestionsOfASummaryFromTheWholeTranscriptNeedATranscriptLineToo() async throws {
        engine = WordEngine(words: [
            0.3: longSentence,
            0.4: "Can we get the staging keys before the demo?",
            0.5: "The weather this week has been kind of strange.",
        ])
        await summaryModel.answerItems(part: "Open questions: What is the weather this week like?", notes: "")
        await summaryModel.answerSummary(with: "Small talk\n## Overview\nThey talked.\n\n## Open questions\n- What is the weather this week like?\n- Can we get the staging keys before the demo?")
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        for level: Float in [0.3, 0.4, 0.5] {
            you.push(tone(2.5, level: level) + silence(3.5))
        }

        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let summary = try await coordinator.summary(of: id)

        XCTAssertTrue(finished)
        XCTAssertEqual(summary, "## Overview\nThey talked.\n\n## Open questions\n- Can we get the staging keys before the demo?", "with no item from the parts, the model writes the whole summary, and its questions get the same check")
    }

    func testFollowUpEmailOpensTheAppsDraftForTheAttendees() async throws {
        let meeting = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [
            MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true),
            MeetingAttendee(name: "Priya Shah", email: "priya@example.com", isMe: false),
            MeetingAttendee(name: "Meera Iyer", email: nil, isMe: false),
            MeetingAttendee(name: "arjun@example.com", email: "arjun@example.com", isMe: false),
            MeetingAttendee(name: "Priya", email: "PRIYA@example.com", isMe: false),
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()

        let editor = try await openFollowUpEmail(meeting, pageSummary: nil, in: coordinator)

        XCTAssertEqual(editor.recipients.map(\.label), ["Priya Shah", "arjun@example.com"], "the user, a person with no address and a repeat address get no chip")
        XCTAssertEqual(editor.subject, "Notes from Release sync")
        XCTAssertEqual(editor.text, "Hi all,\n\nThanks for your time. Here is what we agreed:\n- Ship on Friday\n\nThanks", "the saved summary, from the list")
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [], "no model writes the email")

        editor.addressText = "sana@example, "
        XCTAssertFalse(editor.open(), "text that is not an address stays, and nothing opens")
        XCTAssertEqual(editor.addressText, "sana@example")
        XCTAssertTrue(editor.showsInvalidAddress)
        XCTAssertTrue(openedLinks.isEmpty)
        editor.addressText = "sana@example.com"
        opensLinks = false
        XCTAssertFalse(editor.open())
        XCTAssertTrue(editor.openFailed, "the sheet stays open with the message")
        XCTAssertEqual(
            openedLinks.last?.absoluteString,
            "mailto:priya@example.com,arjun@example.com,sana@example.com?subject=Notes%20from%20Release%20sync"
                + "&body=Hi%20all%2C%0D%0A%0D%0AThanks%20for%20your%20time.%20Here%20is%20what%20we%20agreed%3A%0D%0A-%20Ship%20on%20Friday%0D%0A%0D%0AThanks"
        )
        XCTAssertNil(event("meeting_email_opened"))

        opensLinks = true
        editor.subject = "Release notes"
        editor.text = "Hi all,\n\nWe ship on Friday."
        XCTAssertTrue(editor.open())
        XCTAssertEqual(
            openedLinks.last?.absoluteString,
            "mailto:priya@example.com,arjun@example.com,sana@example.com?subject=Release%20notes&body=Hi%20all%2C%0D%0A%0D%0AWe%20ship%20on%20Friday."
        )
        XCTAssertEqual(event("meeting_email_opened"), [:], "the event has no property")
        XCTAssertTrue(copiedTexts.isEmpty, "a short body goes in the URL")

        editor.copy()
        XCTAssertEqual(copiedTexts.last, "Subject: Release notes\n\nHi all,\n\nWe ship on Friday.", "Copy and Open in Mail carry the same edited email")

        editor.text = String(repeating: "a", count: MeetingMail.bodyLimit + 1)
        XCTAssertTrue(editor.isLong, "the sheet says that Open in Mail copies the text")
        XCTAssertTrue(editor.open())
        XCTAssertEqual(copiedTexts.last, editor.text)
        XCTAssertEqual(
            openedLinks.last?.absoluteString,
            "mailto:priya@example.com,arjun@example.com,sana@example.com?subject=Release%20notes"
        )
    }

    func testFollowUpEmailComesFromTheSummaryInTheWordsOfTheUser() async throws {
        clock = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        let saved = "## Decisions\n- Ship on Thursday"
        let shown = """
        ## Overview
        We planned the launch.

        ## Decisions
        - Ship on Friday.
        - You and Tom will run the demo
        - The team agreed you should lead the review
        - Priya owns design and you are responsible for QA
        - [x] Keep the old plan

        ## Action items
        - [ ] Priya sends the test steps.
        - [x] Arjun booked the room

          - [ ] Send the recording
        - Meera checks the contract
        - [ ] Priya renames the tab to "Your files"
        - [ ] Omar writes “Thank You” on the last slide and sends it to You
        - [ ] Sana changes the banner to ‘Don’t lose your work’
        - [ ] Arjun sends the invite to you@example.com
        - [ ] You will send the deck
        - [ ] Lena will send the numbers to you.
        - [ ] Them will call the bank.
        - [ ] You and Them will book the bus
        - [ ] You to book the hall
        - [ ] Lena will keep you posted on the pricing
        - [ ] Tom presents to Marcus and you are taking notes
        - [ ] Budget approved. Your team owns QA.
        - [ ] You aren't presenting on Friday
        - [ ] You and the team will review the plan
        - [ ] Tom and you are running the demo
        - [ ] Priya will help you do the migration
        - [ ] Sign the NDA by 5 p.m.
        - [ ] Tom said it went better than you thought
        - [ ] Femi, can you send your slides?
        - [ ] Send the slides to all of you
        - [ ] Lena will send you all the recordings
        - [ ] Priya will do your code review
        - [ ] Lena confirmed you own the rollout

        ## Blockers
        - You wait for the quote
        """
        let body = "Hi all,\n\nThanks for your time. Here is what we agreed:\n- Ship on Friday\n- Tom and I will run the demo\n"
            + "- The team agreed I should lead the review\n- Priya owns design and I am responsible for QA\n\n"
            + "Next steps:\n- Priya sends the test steps\n- Meera checks the contract\n- Priya renames the tab to \"Your files\"\n"
            + "- Omar writes “Thank You” on the last slide and sends it to me\n- Sana changes the banner to ‘Don’t lose your work’\n"
            + "- Arjun sends the invite to you@example.com\n"
            + "- I will send the deck\n- Lena will send the numbers to me\n"
            + "- They will call the bank\n- They and I will book the bus\n- Me to book the hall\n- Lena will keep me posted on the pricing\n"
            + "- Tom presents to Marcus and I am taking notes\n- Budget approved. My team owns QA\n- I am not presenting on Friday\n"
            + "- The team and I will review the plan\n- Tom and I are running the demo\n- Priya will help me do the migration\n"
            + "- Sign the NDA by 5 p.m.\n- Tom said it went better than I thought\n- Femi, can you send your slides?\n"
            + "- Send the slides to all of you\n- Lena will send me all the recordings\n- Priya will do my code review\n"
            + "- Lena confirmed I own the rollout\n\nThanks"
        let meeting = try await summarizedMeeting(saved, attendees: [])
        let earlier = try await finishedMeeting(status: .done, endedDaysAgo: 2)
        try await store.saveSummary("## Action items\n- [ ] Lena will send the contract tomorrow.\n- [ ] Tom adds the filter `today` tomorrow", for: earlier.id)
        let coordinator = makeCoordinator()
        await coordinator.start()

        let local = try await openFollowUpEmail(meeting, pageSummary: shown, in: coordinator)
        XCTAssertEqual(
            local.text, body,
            "the page's text, with its edit that is not saved, no done item or item under one, no other section, in the user's words but for a quote, an address, a question and others, with no label of an older summary, with no final period"
        )
        coordinator.updateSettings { $0.summaryModel = .apiEndpoint }
        let hosted = try await openFollowUpEmail(meeting, pageSummary: shown, in: coordinator)
        XCTAssertEqual(hosted.text, body, "the same email for every summary model")
        XCTAssertTrue(hosted.recipients.isEmpty)
        XCTAssertTrue(hosted.open(), "an email with no address opens")
        let kinds = await summaryModel.kinds
        let hostedKinds = await hostedSummaryModel.kinds
        XCTAssertEqual(kinds + hostedKinds, [], "no model gets the summary for an email")

        let nothing = try await openFollowUpEmail(meeting, pageSummary: "## Overview\nWe met.\n\n## Action items\n- [x] Book the room", in: coordinator)
        XCTAssertEqual(nothing.text, "Hi all,\n\nThanks for your time.", "no decision and no open item")
        let dated = try await openFollowUpEmail(earlier, pageSummary: nil, in: coordinator)
        XCTAssertEqual(
            dated.text, "Hi all,\n\nThanks for your time.\n\nNext steps:\n- Lena will send the contract Thu 14 Jan\n- Tom adds the filter `today` Thu 14 Jan\n\nThanks",
            "the day after a meeting of an earlier day is its date, but not in code"
        )

        let unread = try await transcribedMeeting()
        let actions = MeetingActions()
        actions.followUpEmail(unread, summary: nil, meetings: coordinator)
        let refused = await waitUntil { actions.failure != nil }
        XCTAssertTrue(refused)
        XCTAssertEqual(actions.failure?.title, "Couldn’t read the summary")
        XCTAssertNil(actions.emailing, "the sheet does not open")
    }

    func testAQuestionForTheFollowUpEmailOpensItsSheet() async throws {
        let saved = "## Decisions\n- Ship on Friday"
        let edited = "## Decisions\n- Ship on Monday"
        let meeting = try await summarizedMeeting(saved, attendees: [
            MeetingAttendee(name: "Kishan", email: "kishan@example.com", isMe: true),
            MeetingAttendee(name: "Priya Shah", email: "priya@example.com", isMe: false),
        ])
        let coordinator = makeCoordinator()
        await coordinator.start()
        let segments = try await coordinator.transcript(of: meeting.id)
        coordinator.summaryDrafts.open(meeting.id)
        let read = await waitUntil { coordinator.summaryDrafts.text(meeting.id) != nil }
        XCTAssertTrue(read)
        XCTAssertNotNil(coordinator.summaryDrafts.edit(meeting.id, markdown: edited, base: saved, ended: false))
        await summaryModel.answerQuestions(with: ["This meeting does not say.", "This meeting does not say."])
        XCTAssertTrue(coordinator.asks.ask(.question("When do we ship?"), about: meeting, segments: segments, notes: ""))
        let answered = await waitUntil { coordinator.asks.working == nil && coordinator.asks.answers[meeting.id] != nil }
        XCTAssertTrue(answered)
        let before = coordinator.asks.answers[meeting.id]
        let asked = await summaryModel.kinds
        let actions = MeetingActions()
        var sent: [MeetingAskRequest] = []
        func ask(_ question: String, send: (MeetingAskRequest) -> Bool) -> Bool {
            actions.ask(.question(question), about: meeting, isLive: false, meetings: coordinator, send: send)
        }

        XCTAssertTrue(ask("can you draft a quick recap email for the team?") { _ in XCTFail("no Ask runs"); return true }, "the field clears")
        let email = try XCTUnwrap(actions.emailing)
        let editor = MeetingFollowUpEmailEditor(meetings: coordinator, record: email.record, body: email.body)
        XCTAssertEqual(editor.recipients.map(\.label), ["Priya Shah"])
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, asked, "no Ask runs and no model writes the email")
        XCTAssertEqual(editor.text, "Hi all,\n\nThanks for your time. Here is what we agreed:\n- Ship on Monday\n\nThanks", "the summary as the page shows it, with its edit")
        XCTAssertEqual(coordinator.asks.answers[meeting.id], before, "the last answer stays")

        for question in ["Write a follow-up email to Priya.", "Write a follow-up email to Priya Shah."] {
            actions.emailing = nil
            XCTAssertTrue(ask(question) { _ in XCTFail("no Ask runs"); return true }, "Priya is the one other person of the meeting")
            XCTAssertNotNil(actions.emailing)
        }

        actions.emailing = nil
        XCTAssertTrue(ask("Send the minutes of today's quarterly budget review.") { _ in XCTFail("no Ask runs"); return true }, "words before a meeting word name the meeting")
        XCTAssertNotNil(actions.emailing)
        actions.emailing = nil
        XCTAssertTrue(ask("Create a follow-up email.") { _ in XCTFail("no Ask runs"); return true })
        XCTAssertNotNil(actions.emailing)
        actions.emailing = nil
        XCTAssertTrue(ask("Please draft a follow-up email?") { _ in XCTFail("no Ask runs"); return true }, "\"Please\" asks for it")
        XCTAssertNotNil(actions.emailing)

        actions.emailing = nil
        let others = [
            "Write an email to Marcus about the battery",
            "Write Marcus a follow-up email.",
            "Write a follow-up email to Priya and Marcus.",
            "Write a follow-up email to Will.",
            "Write a follow-up email about next quarter.",
            "Write a follow-up email for next week's budget review.",
            "Write a budget recap email.",
            "Write a formal follow-up email.",
            "Write a follow-up email in 50 characters.",
            "Write a follow-up email to the owners.",
            "Write a follow-up email to me.",
            "Write a follow-up email for tomorrow's meeting.",
            "Write a follow-up email about the deadline.",
            "Show me the follow-up email.",
            "What should the follow-up email say?",
            "Will the team send the follow-up email?",
            "Summarize the meeting email.",
            "Can you send me the email we discussed?",
            "Create a follow-up meeting.",
            "Write the follow-up tasks.",
            "Follow-up email: when is it due?",
            "Write a follow-up email for the other meeting.",
            "Email everyone that the meeting is on Friday.",
            "Write a follow-up email for each attendee.",
            "Make a note to send the follow-up email.",
            "follow-up email owner",
            "Email my notes to the team.",
            "Send a follow-up meeting invite.",
            "Send a follow-up email to everyone who has action items.",
            "Do I need to send a follow-up email",
            "Draft an email about what is due on Friday.",
            "Can you draft a follow-up email? Who owns the action items?",
            "Could you draft a follow-up email? Could you include who owns the action items?",
            "Please draft a follow-up email? I should send it today?",
            "Write an email about Monday.",
        ]
        for question in others {
            XCTAssertTrue(ask(question) { request in sent.append(request); return true })
        }
        XCTAssertEqual(sent, others.map(MeetingAskRequest.question), "each goes to the Ask as it is")
        XCTAssertNil(actions.emailing)
        XCTAssertNil(actions.failure)
    }

    func testAQuestionForTheFollowUpEmailSaysWhyWithNoSummary() async throws {
        let summarized = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [])
        let unsummarized = try await transcribedMeeting()
        let unreadable = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [])
        let file = store.folder(for: unreadable.id).appendingPathComponent("summary.md")
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        // As the page sees them, with a summary that it can read: the store keeps the meeting finished, so the start resumes no work.
        var recording = summarized, summarizing = summarized
        recording.status = .recording
        summarizing.status = .summarizing
        let coordinator = makeCoordinator()
        await coordinator.start()
        var sent = 0
        func failure(_ meeting: MeetingRecord, isLive: Bool = false) -> MeetingActionFailure? {
            let actions = MeetingActions()
            let cleared = actions.ask(.question("Write a follow-up email."), about: meeting, isLive: isLive, meetings: coordinator) { _ in
                sent += 1
                return true
            }
            XCTAssertFalse(cleared, "the question stays in the field")
            XCTAssertNil(actions.emailing)
            return actions.failure
        }
        for meeting in [summarized, unsummarized, unreadable] {
            coordinator.summaryDrafts.open(meeting.id)
        }
        let reading = failure(unsummarized)
        let readAll = await waitUntil {
            coordinator.summaryDrafts.text(summarized.id) != nil && coordinator.summaryDrafts.isUnreadable(unreadable.id)
                && !coordinator.summaryDrafts.isReading(unsummarized.id)
        }
        XCTAssertTrue(readAll)

        let live = failure(recording, isLive: true)
        let notReady = failure(summarizing)
        let none = failure(unsummarized)
        let notRead = failure(unreadable)

        XCTAssertEqual(live, MeetingActionFailure(title: "Couldn’t write the follow-up email", message: "The email comes from the summary. Ask again when the meeting ends."))
        XCTAssertEqual(notReady, MeetingActionFailure(title: "Couldn’t write the follow-up email", message: "The summary isn’t ready yet. Ask again when it’s done."))
        XCTAssertEqual(reading, notReady, "while the summary is read")
        XCTAssertEqual(none, MeetingActionFailure(title: "Couldn’t write the follow-up email", message: "This meeting has no summary. The email comes from the summary."))
        XCTAssertEqual(notRead, MeetingActionFailure(title: "Couldn’t read the summary", message: "Open the meeting again to try again."))
        XCTAssertEqual(sent, 0, "no Ask runs")
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [])
    }

    func testMarkdownCopyFollowsTheMeetingAndLeavesOtherFiles() async throws {
        let folder = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let meeting = try await summarizedMeeting("## Decisions\n- Ship on Thursday.", attendees: [
            MeetingAttendee(name: "Priya Shah", email: "priya@example.com", isMe: false),
            MeetingAttendee(name: "Sam Lee", email: nil, isMe: true),
        ])
        try await store.saveNotes("Ask legal.", for: meeting.id)
        let other = try await transcribedMeeting()
        try await store.saveSummary("## Decisions\n- Hire.", for: other.id)
        _ = try await store.update(other.id) { $0.title = "Hiring plan" }
        let day = copyDay(meeting)
        let userFile = folder.appendingPathComponent("\(day) Release sync.md")
        try "My own notes.\n".write(to: userFile, atomically: true, encoding: .utf8)
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
        }
        // A copy is complete when its last transcript line is in it.
        func complete(_ name: String) -> String? {
            let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            return text?.contains("Legal still has to approve the pricing copy first.") == true ? text : nil
        }
        let coordinator = makeCoordinator()
        await coordinator.start()

        coordinator.chooseMarkdownCopyFolder(folder)
        let saved = await waitUntil { complete("\(day) Release sync 2.md") != nil && exists("\(day) Hiring plan.md") }
        let text = complete("\(day) Release sync 2.md") ?? ""

        try await coordinator.rename(meeting.id, to: "Release sync: pricing")
        let renamed = await waitUntil { complete("\(day) Release sync- pricing.md") != nil && !exists("\(day) Release sync 2.md") }
        let renamedText = complete("\(day) Release sync- pricing.md") ?? ""

        // The other meeting's save runs after the save of the moved one.
        try await coordinator.moveToTrash(meeting.id)
        try await coordinator.rename(other.id, to: "Hiring")
        let otherRenamed = await waitUntil { exists("\(day) Hiring.md") }
        let keptInTrash = exists("\(day) Release sync- pricing.md")

        try FileManager.default.removeItem(at: folder.appendingPathComponent("\(day) Release sync- pricing.md"))
        try await coordinator.restore(meeting.id)
        let restored = await waitUntil { complete("\(day) Release sync- pricing.md") != nil }

        try await coordinator.moveToTrash(meeting.id)
        try await coordinator.deleteFromTrash(XCTUnwrap(coordinator.trashed.first))
        let deleted = await waitUntil { !exists("\(day) Release sync- pricing.md") }

        XCTAssertTrue(saved, "the user's file keeps its name; the copy takes the next one")
        XCTAssertTrue(text.hasPrefix("---\nsuniye: \(meeting.id.uuidString)\ntitle: \"Release sync\"\ndate: "))
        XCTAssertTrue(text.contains("\nduration: 30\nattendees: [\"Priya Shah\"]\n---\n\n# Release sync\n\n## Decisions\n- Ship on Thursday.\n\n## Notes\nAsk legal.\n\n## Transcript\n"), text)
        XCTAssertTrue(text.contains("We ship the Android release on Thursday."))
        XCTAssertTrue(renamed, "a rename writes the new name and deletes the old copy")
        XCTAssertTrue(renamedText.contains("title: \"Release sync: pricing\"\n"))
        XCTAssertTrue(otherRenamed)
        XCTAssertTrue(keptInTrash, "Restore can bring the meeting back, so its copy stays")
        XCTAssertTrue(restored)
        XCTAssertTrue(deleted, "a deleted meeting's copy goes")
        XCTAssertEqual(try String(contentsOf: userFile, encoding: .utf8), "My own notes.\n")
        XCTAssertNil(coordinator.markdownCopies.failureText)
    }

    func testMarkdownCopyShowsAFailureAndCatchesUp() async throws {
        // Newest first: Alpha, Beta, Gamma is the order of a full save.
        var meetings: [String: MeetingRecord] = [:]
        for (daysAgo, title) in [(0, "Alpha"), (1, "Beta"), (2, "Gamma")] {
            let meeting = try await transcribedMeeting(daysAgo: daysAgo)
            try await store.saveSummary("## Decisions\n- \(title).", for: meeting.id)
            meetings[title] = try await store.update(meeting.id) { $0.title = title }
        }
        let alpha = try XCTUnwrap(meetings["Alpha"])
        let gamma = try XCTUnwrap(meetings["Gamma"])
        let folder = root.appendingPathComponent("Drive", isDirectory: true)
        func exists(_ name: String, of title: String) -> Bool {
            guard let meeting = meetings[title] else { return false }
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(copyDay(meeting)) \(name).md").path)
        }
        let alphaSummary = store.folder(for: alpha.id).appendingPathComponent("summary.md")
        try FileManager.default.removeItem(at: alphaSummary)
        try FileManager.default.createDirectory(at: alphaSummary, withIntermediateDirectories: false)
        let coordinator = makeCoordinator()
        await coordinator.start()

        // Alpha fails on its summary, then Beta on the folder.
        coordinator.chooseMarkdownCopyFolder(folder)
        let folderFailed = await waitUntil { coordinator.markdownCopies.failureText == "Couldn’t save to this folder. Choose it again." }
        let folderMade = FileManager.default.fileExists(atPath: folder.path)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await coordinator.rename(gamma.id, to: "Gamma plan")
        let caughtUp = await waitUntil {
            exists("Gamma plan", of: "Gamma") && exists("Beta", of: "Beta")
                && coordinator.markdownCopies.failureText?.hasPrefix("Couldn’t save “Alpha”: ") == true
        }

        try FileManager.default.removeItem(at: alphaSummary)
        try "## Decisions\n- Alpha.".write(to: alphaSummary, atomically: true, encoding: .utf8)
        coordinator.chooseMarkdownCopyFolder(folder)
        let repaired = await waitUntil { exists("Alpha", of: "Alpha") && coordinator.markdownCopies.failureText == nil }

        XCTAssertTrue(folderFailed)
        XCTAssertFalse(folderMade, "Suniye does not make a missing folder")
        XCTAssertTrue(caughtUp, "the first good save after a failure saves every meeting; Alpha still fails")
        XCTAssertTrue(repaired, "choosing the same folder saves every meeting again")
    }

    /// The day that starts the name of a meeting's Markdown copy.
    private func copyDay(_ record: MeetingRecord) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: record.startedAt)
    }

    func testFollowUpEmailStopsNoSummaryAndNoAskThatRuns() async throws {
        let summarizing = try await transcribedMeeting(status: .summarizing)
        let emailed = try await summarizedMeeting("## Decisions\n- Ship on Friday", attendees: [])
        let email = "Hi all,\n\nThanks for your time. Here is what we agreed:\n- Ship on Friday\n\nThanks"
        await summaryModel.close()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let summarizingStarted = await waitUntil { await self.summaryModel.waiting }
        XCTAssertTrue(summarizingStarted)

        let duringSummary = try await openFollowUpEmail(emailed, pageSummary: nil, in: coordinator)
        XCTAssertEqual(duringSummary.text, email, "the text is there at once")
        let stillSummarizing = await summaryModel.waiting
        XCTAssertTrue(stillSummarizing, "the summary goes on")
        await summaryModel.open()
        let summarized = await waitUntil { coordinator.record(summarizing.id)?.status == .done }
        XCTAssertTrue(summarized)
        var kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.part(number: 1, count: 1), .overview], "the summary did not start again")

        let segments = try await coordinator.transcript(of: emailed.id)
        await summaryModel.answerQuestions(with: ["We ship on Friday [1 00:45]."])
        await summaryModel.close()
        XCTAssertTrue(coordinator.asks.ask(.question("When do we ship?"), about: emailed, segments: segments, notes: ""))
        let askStarted = await waitUntil { await self.summaryModel.waiting }
        XCTAssertTrue(askStarted)
        let duringAsk = try await openFollowUpEmail(emailed, pageSummary: nil, in: coordinator)
        XCTAssertEqual(duringAsk.text, email)
        let stillAsking = await summaryModel.waiting
        XCTAssertTrue(stillAsking, "the Ask goes on")
        await summaryModel.open()
        let answered = await waitUntil { coordinator.asks.answers[emailed.id] != nil }
        XCTAssertTrue(answered)
        kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [.part(number: 1, count: 1), .overview, .answer], "the Ask did not start again")
    }

    /// The list that the answer to `question` shows, as its view reads it.
    private func openWork(_ question: String, in coordinator: MeetingCoordinator) async throws -> (ask: MeetingOpenWorkAsk, list: MeetingOpenWorkList) {
        XCTAssertTrue(coordinator.askLibrary(.question(question), in: .all))
        let answered = await waitUntil { coordinator.asks.libraryAnswer?.request == .question(question) }
        XCTAssertTrue(answered, question)
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        guard case let .openWork(ask) = answer.content else {
            XCTFail("a list of open action items: \(question)")
            throw CancellationError()
        }
        let source = await coordinator.openWorkSource(of: answer.meetings)
        return (ask, MeetingOpenWorkList(ask, groups: source.groups, meetings: source.meetings, checkedHere: [], calendar: .current))
    }

    /// A finished meeting with this saved summary, linked to an event with
    /// these people.
    private func summarizedMeeting(_ summary: String, attendees: [MeetingAttendee]) async throws -> MeetingRecord {
        let meeting = try await linkedMeeting(attendees: attendees)
        try await store.saveSummary(summary, for: meeting.id)
        return meeting
    }

    /// A finished meeting with these lines, linked to an event with these
    /// people.
    private func linkedMeeting(daysAgo: Int = 0, _ lines: [(MeetingTrack, String)] = releaseLines, attendees: [MeetingAttendee]) async throws -> MeetingRecord {
        let meeting = try await transcribedMeeting(daysAgo: daysAgo, lines)
        let start = meeting.startedAt
        return try await store.update(meeting.id) {
            $0.event = MeetingEvent(
                id: MeetingEventID(identifier: "release-sync", start: start),
                seriesID: nil,
                calendarID: "work",
                title: "Release sync",
                end: start.addingTimeInterval(1_800),
                isAllDay: false,
                isDeclined: false,
                attendees: attendees,
                location: nil,
                callLink: nil
            )
        }
    }

    /// Follow-up Email… from the page (with the page's summary) or from the
    /// list (nil): the state of the sheet that opens.
    private func openFollowUpEmail(_ meeting: MeetingRecord, pageSummary: String?, in coordinator: MeetingCoordinator) async throws -> MeetingFollowUpEmailEditor {
        let actions = MeetingActions()
        actions.followUpEmail(meeting, summary: pageSummary, meetings: coordinator)
        let opened = await waitUntil { actions.emailing != nil }
        XCTAssertTrue(opened)
        let email = try XCTUnwrap(actions.emailing)
        return MeetingFollowUpEmailEditor(meetings: coordinator, record: email.record, body: email.body)
    }

    func testAnImportedAudioFileBecomesAMeetingWithATranscriptAndSummary() async throws {
        let today = try await finishedMeeting(status: .done, endedDaysAgo: 0)
        let created = clock.addingTimeInterval(-2 * 24 * 60 * 60)
        // Speech on the left channel only: the mix of both channels has the
        // level of the one sentence.
        let file = try audioFile("interview.wav", sampleRate: 44_100, channels: [tone44k(2.5, level: 0.6) + silence44k(0.5), silence44k(3)], created: created)
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.audioRetention = .sevenDays }
        await summaryModel.close()
        await coordinator.start()

        coordinator.importFile(file)
        let card = try XCTUnwrap(coordinator.imports.first)
        let published = await waitUntil { coordinator.record(card.id) != nil }
        let record = try XCTUnwrap(coordinator.record(card.id))
        let segments = try await store.savedSegments(of: card.id)
        let samples = try MeetingAudioFileReader.sampleCount(at: store.audioURL(.you, for: card.id))
        let track = try AVAudioFile(forReading: store.audioURL(.you, for: card.id)).fileFormat

        XCTAssertEqual(card.fileName, "interview.wav")
        XCTAssertTrue(published)
        XCTAssertEqual(coordinator.imports, [], "the card goes when the meeting joins the list")
        XCTAssertEqual(record.title, "interview")
        XCTAssertEqual(record.titleSource, .placeholder)
        XCTAssertEqual(record.startedAt.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(record.endedAt?.timeIntervalSince(record.startedAt) ?? 0, 3, accuracy: 0.01)
        XCTAssertEqual(record.tracks, [.you])
        XCTAssertEqual(record.status, .summarizing)
        XCTAssertEqual(coordinator.meetings.map(\.id), [today.id, card.id], "the list keeps the order of the start dates")
        XCTAssertEqual(segments.map(\.text), [longSentence], "the transcript comes from the mix of both channels")
        XCTAssertEqual(Double(samples), 3 * Double(rate), accuracy: 16)
        XCTAssertEqual(track.sampleRate, Double(rate))
        XCTAssertEqual(track.channelCount, 1)
        XCTAssertTrue(coordinator.audioOnMac.contains(card.id))
        XCTAssertEqual(stagedImports(), [], "the files moved to the meeting")
        XCTAssertEqual(event("meeting_imported"), ["kind": .label("audio")])

        await summaryModel.open()
        let summarized = await waitUntil { coordinator.record(card.id)?.status == .done }
        XCTAssertTrue(summarized)
        XCTAssertEqual(coordinator.record(card.id)?.title, "Release plan", "the summary's title replaces the file name")
    }

    func testCancelEndsAnImportThatWaitsOrTranscribes() async throws {
        let first = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 0)
        let second = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 1)
        let file = try audioFile("call.wav", sampleRate: 16_000, channels: [tone(2.5, level: 0.3) + silence(0.5)])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.transcriptModel = .cohereTranscribe2 }
        await coordinator.start()

        // Behind another transcript: the card and the files go at once.
        await transcriptEngine.close()
        coordinator.finishTranscript(first.id)
        let firstDecodes = await waitUntil { await self.transcriptEngine.waiting }
        coordinator.importFile(file)
        let waiting = try XCTUnwrap(coordinator.imports.first)
        let waits = await waitUntil { coordinator.imports.first?.step == .waiting }
        let stagedWhileWaiting = await waitUntil { self.stagedImports() == [waiting.id] }
        coordinator.cancelImport(waiting.id)
        let cardGone = coordinator.imports.isEmpty
        let filesGone = await waitUntil { self.stagedImports().isEmpty }
        await transcriptEngine.open()
        let firstDone = await waitUntil { coordinator.transcriptPasses[first.id] == nil }

        XCTAssertTrue(firstDecodes)
        XCTAssertTrue(waits)
        XCTAssertTrue(stagedWhileWaiting)
        XCTAssertTrue(cardGone)
        XCTAssertTrue(filesGone, "the files of a waiting import go before the transcript ahead of it ends")
        XCTAssertTrue(firstDone)

        // While its audio decodes: the decode stops, the engine unloads, and
        // the next transcript runs.
        await transcriptEngine.close()
        coordinator.importFile(file)
        let decoding = try XCTUnwrap(coordinator.imports.first)
        let blocked = await waitUntil { await self.transcriptEngine.waiting }
        coordinator.cancelImport(decoding.id)
        let decodeCanceled = await waitUntil { await self.transcriptEngine.canceled == 1 }
        let unloaded = await waitUntil { await self.transcriptEngine.unloads == 2 }
        let cleaned = await waitUntil { self.stagedImports().isEmpty }
        await transcriptEngine.open()
        coordinator.finishTranscript(second.id)
        let secondDone = await waitUntil { coordinator.record(second.id)?.status.hasFinalTranscript == true }

        XCTAssertTrue(blocked)
        XCTAssertTrue(coordinator.imports.isEmpty)
        XCTAssertTrue(decodeCanceled)
        XCTAssertTrue(unloaded)
        XCTAssertTrue(cleaned)
        XCTAssertTrue(secondDone, "the transcript after a canceled import runs")
        let calls = await transcriptEngine.calls
        let unloads = await transcriptEngine.unloads
        let sharedCalls = await engine.calls
        XCTAssertEqual(calls, 3, "one chunk for each of the two meetings and one for the import that decoded; none for the import that waited")
        XCTAssertEqual(unloads, 3, "the import that waited loaded no engine")
        XCTAssertEqual(sharedCalls, 0)
        XCTAssertNil(coordinator.record(waiting.id))
        XCTAssertNil(coordinator.record(decoding.id))
    }

    func testAnImportRefusesAFileItCannotUse() async throws {
        let empty = try audioFile("empty.wav", sampleRate: 16_000, channels: [[]])
        let text = root.appendingPathComponent("notes.m4a")
        try Data("Not audio.".utf8).write(to: text)
        let standup = try audioFile("standup.wav", sampleRate: 16_000, channels: [tone(2.5, level: 0.3) + silence(0.5)])
        let coordinator = makeCoordinator()
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()

        coordinator.importFile(text)
        coordinator.importFile(empty)
        let refused = await waitUntil { notices.count == 2 }
        freeBytes = 1_000
        coordinator.importFile(standup)
        let refusedForSpace = await waitUntil { notices.count == 3 }

        XCTAssertTrue(refused)
        XCTAssertTrue(refusedForSpace)
        let refusals = notices.compactMap { notice -> String? in
            guard case let .notImported(fileName, reason) = notice else { return nil }
            return "\(fileName): \(reason)"
        }
        XCTAssertEqual(refusals.sorted(), [
            "empty.wav: The file has no audio.",
            "notes.m4a: Suniye can’t read audio from this file.",
            "standup.wav: Your Mac doesn’t have enough free space.",
        ])
        XCTAssertTrue(coordinator.imports.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: importsFolder.path), "a refused file writes nothing")
        XCTAssertEqual(coordinator.meetings, [])
    }

    func testATranscriptAskedDuringARecordingWaitsForIt() async throws {
        let earlier = try await finishedMeeting(status: .notTranscribed, endedDaysAgo: 1)
        let file = try audioFile("call.wav", sampleRate: 16_000, channels: [tone(2.5, level: 0.3) + silence(0.5)])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)

        coordinator.finishTranscript(earlier.id)
        coordinator.importFile(file)
        let card = try XCTUnwrap(coordinator.imports.first)
        let importWaits = await waitUntil { coordinator.imports.first?.step == .waiting }
        let finishWaits = coordinator.transcriptPasses[earlier.id]?.waiting
        you.push(tone(2.5, level: 0.3) + silence(0.5))
        await coordinator.stop()
        let allDone = await waitUntil {
            [id, earlier.id, card.id].allSatisfy { coordinator.record($0)?.status.hasFinalTranscript == true }
        }

        XCTAssertEqual(finishWaits, true, "Finish Transcript waits for the transcript of the recording")
        XCTAssertTrue(importWaits)
        XCTAssertTrue(allDone)
    }

    func testAnOtterTranscriptImportsWithItsSpeakersAndTimes() async throws {
        let created = clock.addingTimeInterval(-2 * 24 * 60 * 60)
        let file = try transcriptFile("standup_otter_ai.txt", """
        Malvika Sharan  0:16
        So, official welcome to Open Life Science from my side.
        We ship the Android release on Thursday after the review with the whole team.

        Ana Ruiz  0:37
        Thanks. The design review moved to Monday afternoon, and Priya owns the pricing copy.
        Transcribed by https://otter.ai
        """, created: created, modified: clock.addingTimeInterval(-60))
        let coordinator = makeCoordinator()
        await summaryModel.close()
        await coordinator.start()

        coordinator.importFile(file)
        let card = try XCTUnwrap(coordinator.imports.first)
        let published = await waitUntil { coordinator.record(card.id) != nil }
        let record = try XCTUnwrap(coordinator.record(card.id))
        let segments = try await store.savedSegments(of: card.id)

        XCTAssertTrue(published)
        XCTAssertEqual(card.step, .preparing)
        XCTAssertEqual(coordinator.imports, [])
        XCTAssertEqual(record.title, "standup", "the Otter file name ending goes")
        XCTAssertEqual(record.startedAt.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1, "the creation date, not the modification date")
        XCTAssertEqual(record.endedAt?.timeIntervalSince(record.startedAt) ?? 0, 39, accuracy: 0.01, "the last line ends 2 s after it starts")
        XCTAssertEqual(record.tracks, [])
        XCTAssertEqual(record.status, .summarizing)
        XCTAssertEqual(record.speakerLabels, .named)
        XCTAssertEqual(segments.map(\.speaker), ["Malvika Sharan", "Ana Ruiz"])
        XCTAssertEqual(segments.map { $0.audioStart / rate }, [16, 37])
        XCTAssertEqual(segments.map { $0.audioEnd / rate }, [37, 39], "a line ends where the next one starts")
        XCTAssertEqual(segments.last?.text, "Thanks. The design review moved to Monday afternoon, and Priya owns the pricing copy.", "the Otter footer is no line")
        XCTAssertFalse(coordinator.audioOnMac.contains(card.id), "no audio: no playback and no new transcript")
        XCTAssertEqual(stagedImports(), [])
        XCTAssertEqual(event("meeting_imported"), ["kind": .label("transcript")])

        await summaryModel.open()
        let summarized = await waitUntil { coordinator.record(card.id)?.status == .done }
        XCTAssertTrue(summarized)
        let inputs = await summaryModel.inputs.joined(separator: "\n")
        XCTAssertTrue(inputs.contains("Malvika Sharan: So, official welcome to Open Life Science from my side. We ship the Android release"), "one turn of the joined text lines")
        XCTAssertTrue(inputs.contains("Ana Ruiz: Thanks."))
        XCTAssertTrue(inputs.contains("Do not assume which speaker is the user."))
        XCTAssertFalse(inputs.contains("\"You\" is the user"))
    }

    func testAnImportedTranscriptKeepsItsSpeakersInAskAnswers() async throws {
        let recorded = try await transcribedMeeting()
        func sentence(_ words: Int) -> String {
            "The" + String(repeating: " launch", count: words - 2) + " checklist."
        }
        let long = [sentence(35), sentence(35), sentence(20)].joined(separator: " ")
        let file = try transcriptFile("review.vtt", """
        WEBVTT

        1
        00:00:40.000 --> 00:00:44.000
        <v Priya Shah>We ship the Android release on Thursday.</v>

        2
        00:00:44.000 --> 00:00:46.000
        The Android release notes go out on Friday.

        3
        00:00:47.000 --> 00:00:52.000 align:start
        <v.loud Arjun Rao>Thanks, I will tell the <b>team</b>.

        4
        00:01:00.000 --> 00:01:30.000
        <v Arjun Rao>\(long)
        """, created: clock.addingTimeInterval(-2 * 24 * 60 * 60))
        let coordinator = makeCoordinator()
        await coordinator.start()
        coordinator.importFile(file)
        let card = try XCTUnwrap(coordinator.imports.first)
        let summarized = await waitUntil { coordinator.record(card.id)?.status == .done }
        let segments = try await coordinator.transcript(of: card.id)

        XCTAssertTrue(summarized)
        XCTAssertEqual(segments.map(\.speaker), ["Priya Shah", nil, "Arjun Rao", "Arjun Rao", "Arjun Rao"])
        XCTAssertEqual(try XCTUnwrap(segments.dropFirst(2).first).text, "Thanks, I will tell the team.")
        XCTAssertEqual(segments.suffix(2).map { MeetingTranscript.wordCount(of: [$0]) }, [35, 55], "a line of 90 words is stored as whole sentences of at most 60 words")
        XCTAssertEqual(segments.suffix(2).map { $0.audioStart / rate }, [60, 60])
        XCTAssertEqual(MeetingTranscript.turns(segments, timeline: nil, speakerLabels: .named).last, "Arjun Rao: Thanks, I will tell the team. " + long, "a turn joins the pieces")

        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [00:40]."])
        try await ask("When do we ship the Android release?", about: card.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[card.id] != nil }
        XCTAssertTrue(answered)
        let saved = try XCTUnwrap(coordinator.asks.answers[card.id])
        XCTAssertEqual(saved.answer.sentences.first?.cite?.seconds, 40)
        XCTAssertEqual(saved.answer.sentences.first?.cite?.segment(in: segments)?.speaker, "Priya Shah")
        let asked = await summaryModel.inputs.last ?? ""
        XCTAssertTrue(asked.contains("[00:40] Priya Shah: We ship the Android release on Thursday."), asked)
        XCTAssertTrue(asked.contains("[00:44] Speaker: The Android release notes go out on Friday."), "a line with no name is \"Speaker\"")

        await summaryModel.answerQuestions(with: ["This meeting does not say.", "Line: We ship the Android release on Thursday.\nAnswer: Priya ships the Android release [00:40]."])
        try await ask("Who ships the Android release?", about: card.id, in: coordinator)
        let named = await waitUntil { coordinator.asks.answers[card.id]?.answer.sentences.first?.text == "Priya ships the Android release." }
        XCTAssertTrue(named, "a line says the name of its speaker")

        await summaryModel.answerQuestions(with: ["We ship the Android release on Thursday [1 00:40]."])
        XCTAssertTrue(coordinator.askAllMeetings(.question("When do we ship the Android release?")))
        let libraryAnswered = await waitUntil { coordinator.asks.libraryAnswer != nil }
        XCTAssertTrue(libraryAnswered)
        let answer = try XCTUnwrap(coordinator.asks.libraryAnswer)
        XCTAssertEqual(answer.read, [card.id, recorded.id])
        guard case let .answer(text) = answer.content else { return XCTFail("an answer") }
        XCTAssertEqual(text.sentences.first?.cite?.meetingID, card.id)
        let library = await summaryModel.inputs.last ?? ""
        XCTAssertTrue(library.contains("[1 00:40] Priya Shah: We ship the Android release on Thursday."), "the index keeps the speaker")
        XCTAssertTrue(library.contains("[1 00:44] Speaker: The Android release notes go out on Friday."), "and no speaker for a line without one")
        XCTAssertTrue(library.contains("[2 00:45] User: We ship the Android release on Thursday."), "a recorded meeting keeps its labels")
    }

    func testAMarkdownTranscriptImportsItsTimedLines() async throws {
        let file = try transcriptFile("sync.md", """
        # Weekly sync

        ## Transcript
        - **Priya Shah** [00:30]: Keep __init__ and foo__bar as they are.
        It holds until March.
        #1 priority stays.
        ## Action items
        [00:10] *Arjun Rao*: I'll send the notes.
        ```
        ---
        """, utf16: true)
        let coordinator = makeCoordinator()
        await coordinator.start()

        coordinator.importFile(file)
        let card = try XCTUnwrap(coordinator.imports.first)
        let published = await waitUntil { coordinator.record(card.id) != nil }
        let record = try XCTUnwrap(coordinator.record(card.id))
        let segments = try await store.savedSegments(of: card.id)

        XCTAssertTrue(published)
        XCTAssertEqual(segments.map(\.speaker), ["Arjun Rao", "Priya Shah"], "the lines in time order, the names without their marks")
        XCTAssertEqual(segments.map(\.text), ["I'll send the notes.", "Keep __init__ and foo__bar as they are. It holds until March. #1 priority stays."], "a row with no time joins the line before it; a heading, a fence or a rule joins nothing")
        XCTAssertEqual(segments.map { $0.audioStart / rate }, [10, 30])
        XCTAssertEqual(segments.map { $0.audioEnd / rate }, [30, 32])
        XCTAssertEqual(record.endedAt?.timeIntervalSince(record.startedAt) ?? 0, 32, accuracy: 0.01)
        XCTAssertEqual(record.status, .noSpeech, "fewer than 25 words: no summary")
        let kinds = await summaryModel.kinds
        XCTAssertEqual(kinds, [])
    }

    func testATimedTextFileKeepsItsTimesNamesAndSpeech() async throws {
        let file = try transcriptFile("call.txt", """
        [00:05] Priya Shah: Replay [00:30]: listen carefully.
        Meet at  9:30
        [00:12] __admin__: That works.
        """)
        let coordinator = makeCoordinator()
        await coordinator.start()

        coordinator.importFile(file)
        let card = try XCTUnwrap(coordinator.imports.first)
        let published = await waitUntil { coordinator.record(card.id) != nil }
        let segments = try await store.savedSegments(of: card.id)

        XCTAssertTrue(published)
        XCTAssertEqual(segments.map(\.speaker), ["Priya Shah", "__admin__"], "a leading time comes first; a text file keeps its marks")
        XCTAssertEqual(segments.map(\.text), ["Replay [00:30]: listen carefully. Meet at  9:30", "That works."], "a row that looks like an Otter header joins the line before it")
        XCTAssertEqual(segments.map { $0.audioStart / rate }, [5, 12])
    }

    func testOnlyAFileThatNamesItsSpeakersGivesNames() async throws {
        func cues(_ texts: [String]) -> String {
            texts.enumerated().map { String(format: "%d\n00:00:%02d.000 --> 00:00:%02d.000\n%@", $0 + 1, $0 * 2, $0 * 2 + 2, $1) }.joined(separator: "\n\n")
        }
        let talk = (1 ... 11).map { "Point \($0) of the talk." }
        let coordinator = makeCoordinator()
        await coordinator.start()
        func imported(_ name: String, _ text: String) async throws -> (record: MeetingRecord, segments: [MeetingSegment]) {
            coordinator.importFile(try transcriptFile(name, text))
            let card = try XCTUnwrap(coordinator.imports.last)
            let published = await waitUntil { coordinator.record(card.id) != nil }
            XCTAssertTrue(published, name)
            return (try XCTUnwrap(coordinator.record(card.id)), try await store.savedSegments(of: card.id))
        }

        let question = "And a last question: who owns the pricing copy?"
        for (name, text) in [
            ("talk.vtt", "WEBVTT\n\n" + cues(talk + [question])),
            ("talk.srt", cues(talk + [question])),
            ("talk.txt", (talk + [question]).enumerated().map { "[00:\($0 + 10)] \($1)" }.joined(separator: "\n")),
            ("clip.srt", cues(["Good morning.", question, "Thanks."])),
        ] {
            let unnamed = try await imported(name, text)
            XCTAssertNil(unnamed.record.speakerLabels, name)
            XCTAssertTrue(unnamed.segments.allSatisfy { $0.speaker == nil }, name)
            XCTAssertTrue(unnamed.segments.contains { $0.text == question }, name)
        }

        let zoom = try await imported("zoom.vtt", "WEBVTT\n\n" + cues(["Recording in progress."] + talk.dropLast().map { "Priya Shah: \($0)" } + ["Arjun Rao: Thanks."]))
        XCTAssertEqual(zoom.record.speakerLabels, .named)
        XCTAssertEqual(zoom.segments.map(\.speaker), [nil] + Array(repeating: "Priya Shah", count: 10) + ["Arjun Rao"], "a first line with no name, and a person who speaks one time")

        let otter = try await imported("otter.srt", cues(["Priya Shah: Good morning."] + talk))
        XCTAssertEqual(otter.segments.map(\.speaker), Array(repeating: "Priya Shah", count: 12), "the name is on the first line of a turn only")
    }

    func testATranscriptWithoutTimesOrLongerThanTheLimitIsRefused() async throws {
        let notes = try transcriptFile("notes.txt", "Priya: We ship the Android release on Thursday.\nArjun: Fine.")
        let long = try transcriptFile("offsite.srt", "1\n00:00:01,000 --> 00:00:04,000\nWelcome.\n\n2\n04:00:00,000 --> 04:00:03,000\nThanks, everyone.")
        let coordinator = makeCoordinator()
        var notices: [MeetingNotice] = []
        coordinator.onNotice = { notices.append($0) }
        await coordinator.start()

        coordinator.importFile(notes)
        coordinator.importFile(long)
        let refused = await waitUntil { notices.count == 2 }

        XCTAssertTrue(refused)
        let refusals = notices.compactMap { notice -> String? in
            guard case let .notImported(fileName, reason) = notice else { return nil }
            return "\(fileName): \(reason)"
        }
        XCTAssertEqual(refusals.sorted(), [
            "notes.txt: Suniye couldn’t find a transcript with times in this file.",
            "offsite.srt: The file is longer than 4 hours.",
        ])
        XCTAssertTrue(coordinator.imports.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: importsFolder.path), "a refused file writes nothing")
        XCTAssertEqual(coordinator.meetings, [])
        XCTAssertNil(event("meeting_imported"))
    }

    /// UTF-8, or UTF-16 with a byte order mark.
    private func transcriptFile(_ name: String, _ text: String, utf16: Bool = false, created: Date? = nil, modified: Date? = nil) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = utf16 ? Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data()) : Data(text.utf8)
        try data.write(to: url)
        if let created {
            try FileManager.default.setAttributes([.creationDate: created, .modificationDate: modified ?? created], ofItemAtPath: url.path)
        }
        return url
    }

    private var importsFolder: URL {
        store.rootDirectory.appendingPathComponent(".imports", isDirectory: true)
    }

    /// The meetings of imports that have files on the disk.
    private func stagedImports() -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: importsFolder.path)) ?? []).compactMap(UUID.init(uuidString:))
    }

    /// A 16-bit WAV file with one array of samples per channel.
    private func audioFile(_ name: String, sampleRate: Double, channels: [[Float]], created: Date? = nil) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let frames = channels[0].count
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: channels.count,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                ],
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            if frames > 0 {
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for (index, samples) in channels.enumerated() {
                    buffer.floatChannelData?[index].update(from: samples, count: frames)
                }
                try file.write(from: buffer)
            }
        }
        if let created {
            try FileManager.default.setAttributes([.creationDate: created, .modificationDate: created], ofItemAtPath: url.path)
        }
        return url
    }

    // MARK: - Microphone follows the call

    func testTheMicrophoneFollowsTheCallAppAfterThreeSilentMinutesAndUndoGoesBack() async throws {
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")

        let judgedAt170 = await feed(170, you: roomNoise, through: 170, in: session)
        let cardAt170 = coordinator.callCard
        let judgedAt180 = await feed(10, you: roomNoise, through: 180, in: session)
        let switched = await waitUntil { coordinator.callCard != nil }
        let card = try XCTUnwrap(coordinator.callCard)
        let banner = session.changedInput
        await coordinator.undoMicrophoneSwitch(card: card)
        let judgedAt400 = await feed(220, you: roomNoise, through: 400, in: session)

        XCTAssertTrue(judgedAt170)
        XCTAssertNil(cardAt170, "no switch before 3 minutes with no speech")
        XCTAssertTrue(judgedAt180)
        XCTAssertTrue(switched)
        XCTAssertEqual(card, .microphoneSwitched(zoom, from: "Yeti", to: "MacBook Air Microphone", endsAt: clock + 20))
        XCTAssertEqual(banner, "MacBook Air Microphone", "the page banner names the new microphone")
        XCTAssertTrue(judgedAt400)
        XCTAssertEqual(you.inputChoices, ["built-in", "yeti"], "Undo goes back to the first microphone, and the rule ends")
        XCTAssertNil(coordinator.callCard)
        await coordinator.stop()
    }

    func testUndoGoesBackToTheAutomaticMicrophoneChoice() async throws {
        let (coordinator, session) = try await recordZoomCall(startChoice: nil)

        _ = await feed(180, you: roomNoise, through: 180, in: session)
        let switched = await waitUntil { coordinator.callCard != nil }
        await coordinator.undoMicrophoneSwitch(card: try XCTUnwrap(coordinator.callCard))

        XCTAssertTrue(switched)
        XCTAssertEqual(you.inputChoices, ["built-in", nil], "the recording started with the automatic choice")
        await coordinator.stop()
    }

    func testASilentMicrophoneAsksBeforeTheSwitch() async throws {
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")
        you.candidates["airpods"] = MeetingInputCandidate(deviceID: "airpods", fromName: "Yeti", toName: "AirPods Pro")
        you.answersSwitch = { _ in .switched(from: "Yeti", to: "AirPods Pro") }

        _ = await feed(180, you: 0, through: 180, in: session)
        let asked = await waitUntil { coordinator.callCard != nil }
        let firstCard = try XCTUnwrap(coordinator.callCard)
        microphone.inputDevices[zoom.bundleID] = ["airpods"]
        await coordinator.switchMicrophone(card: firstCard)
        let cardAfterMovedCall = coordinator.callCard
        let choicesAfterMovedCall = you.inputChoices

        let judgedAt350 = await feed(170, you: 0, through: 350, in: session)
        let cardAt350 = coordinator.callCard
        _ = await feed(10, you: 0, through: 360, in: session)
        let askedAgain = await waitUntil { coordinator.callCard != nil }
        let secondCard = try XCTUnwrap(coordinator.callCard)
        await coordinator.switchMicrophone(card: secondCard)

        XCTAssertTrue(asked)
        XCTAssertEqual(firstCard, .microphoneOffer(zoom, from: "Yeti", to: "MacBook Air Microphone", deviceID: "built-in", endsAt: clock + 20))
        XCTAssertNil(cardAfterMovedCall, "Switch closes the card")
        XCTAssertEqual(choicesAfterMovedCall, [], "Zoom moved to another microphone, so Switch changes nothing")
        XCTAssertTrue(judgedAt350)
        XCTAssertNil(cardAt350, "the card counts the 3 minutes again from when it showed")
        XCTAssertTrue(askedAgain)
        XCTAssertEqual(secondCard, .microphoneOffer(zoom, from: "Yeti", to: "AirPods Pro", deviceID: "airpods", endsAt: clock + 20))
        XCTAssertEqual(you.inputChoices, ["airpods"])
        XCTAssertNil(coordinator.callCard, "Switch shows no second card")
        XCTAssertEqual(session.changedInput, "AirPods Pro", "the page banner names the new microphone")
        await coordinator.stop()
    }

    func testAFailedSwitchOnTheAskCardShowsAToastAndNotNowEndsTheRule() async throws {
        var notices: [MeetingNotice] = []
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")
        coordinator.onNotice = { notices.append($0) }
        you.answersSwitch = { _ in .failed }

        _ = await feed(180, you: 0, through: 180, in: session)
        let asked = await waitUntil { coordinator.callCard != nil }
        await coordinator.switchMicrophone(card: try XCTUnwrap(coordinator.callCard))
        let noticesAfterFailure = notices
        _ = await feed(180, you: 0, through: 360, in: session)
        let askedAgain = await waitUntil { coordinator.callCard != nil }
        coordinator.dismissMicrophoneCard(card: try XCTUnwrap(coordinator.callCard))
        let judgedAt580 = await feed(220, you: 0, through: 580, in: session)

        XCTAssertTrue(asked)
        XCTAssertEqual(noticesAfterFailure, [.microphoneNotSwitched("MacBook Air Microphone")])
        XCTAssertTrue(askedAgain)
        XCTAssertTrue(judgedAt580)
        XCTAssertNil(coordinator.callCard, "Not Now ends the rule for this recording")
        XCTAssertEqual(you.inputChoices, ["built-in"])
        await coordinator.stop()
    }
    func testSpeechOrAMuteHoldsTheMicrophoneCountAndAPauseClosesTheCard() async throws {
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")

        _ = await feed(90, you: roomNoise, through: 90, in: session)
        _ = await feed(10, you: 0.3, through: 100, in: session)
        let judgedAt270 = await feed(170, you: roomNoise, through: 270, in: session)
        let cardAfterSpeech = coordinator.callCard
        coordinator.setMicrophoneMuted(true)
        let judgedAt330 = await feed(60, you: roomNoise, through: 330, in: session)
        let cardDuringMute = coordinator.callCard
        coordinator.setMicrophoneMuted(false)
        let judgedAt500 = await feed(170, you: roomNoise, through: 500, in: session)
        let cardAfterMute = coordinator.callCard
        _ = await feed(10, you: roomNoise, through: 510, in: session)
        let switched = await waitUntil { coordinator.callCard != nil }
        await coordinator.pause()

        XCTAssertTrue(judgedAt270)
        XCTAssertNil(cardAfterSpeech, "speech at 1:40 counts the 3 minutes from there")
        XCTAssertTrue(judgedAt330)
        XCTAssertNil(cardDuringMute, "no switch while the microphone is muted")
        XCTAssertTrue(judgedAt500)
        XCTAssertNil(cardAfterMute, "the count starts again when the mute ends")
        XCTAssertTrue(switched)
        XCTAssertEqual(you.inputChoices, ["built-in"])
        XCTAssertNil(coordinator.callCard, "Pause closes the card")
        await coordinator.stop()
    }

    func testNoSwitchWhenTheCallAppMicrophoneIsUnknownOrAmbiguousOrFails() async throws {
        var notices: [MeetingNotice] = []
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")
        coordinator.onNotice = { notices.append($0) }

        microphone.inputDevices = [:]
        let judgedUnknown = await feed(190, you: roomNoise, through: 190, in: session)
        let choicesWhenUnknown = you.inputChoices
        microphone.inputDevices = [zoom.bundleID: ["built-in", "airpods"]]
        let judgedAmbiguous = await feed(10, you: roomNoise, through: 200, in: session)
        let choicesWhenAmbiguous = you.inputChoices
        microphone.inputDevices = [zoom.bundleID: ["airpods"]]
        let judgedNoCandidate = await feed(10, you: roomNoise, through: 210, in: session)
        let choicesWithNoCandidate = you.inputChoices
        microphone.inputDevices = [zoom.bundleID: ["built-in"]]
        you.answersSwitch = { _ in .failed }
        let judgedFailure = await feed(10, you: roomNoise, through: 220, in: session)
        let cardAfterFailure = coordinator.callCard
        let choicesAfterFailure = you.inputChoices
        you.candidates["airpods"] = MeetingInputCandidate(deviceID: "airpods", fromName: "Yeti", toName: "AirPods Pro")
        you.answersSwitch = { _ in .switched(from: "Yeti", to: "AirPods Pro") }
        microphone.inputDevices = [zoom.bundleID: ["airpods"]]
        let switched = await waitUntil { coordinator.callCard != nil }

        XCTAssertTrue(judgedUnknown)
        XCTAssertEqual(choicesWhenUnknown, [], "Zoom's microphone is unknown")
        XCTAssertTrue(judgedAmbiguous)
        XCTAssertEqual(choicesWhenAmbiguous, [], "Zoom records from two microphones")
        XCTAssertTrue(judgedNoCandidate)
        XCTAssertEqual(choicesWithNoCandidate, [], "the capture cannot use Zoom's microphone")
        XCTAssertTrue(judgedFailure)
        XCTAssertEqual(choicesAfterFailure.first, "built-in")
        XCTAssertNil(cardAfterFailure, "a failed switch shows no card")
        XCTAssertEqual(notices, [], "and no toast")
        XCTAssertTrue(switched, "a failed switch keeps the count, so a later microphone of the call follows at once")
        XCTAssertEqual(coordinator.callCard, .microphoneSwitched(zoom, from: "Yeti", to: "AirPods Pro", endsAt: clock + 20))
        await coordinator.stop()
    }
    func testACheckThatWaitsForTheCaptureSeesTheCallMoveAndTheCountStartAgain() async throws {
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")
        you.holdsCandidate = "built-in"

        you.push(tone(1, level: roomNoise).repeated(180))
        them.push(tone(1, level: 0.3).repeated(180))
        let firstWait = await waitUntil { you.candidateWaits }
        microphone.inputDevices = [zoom.bundleID: ["airpods"]]
        you.answerCandidate()
        let judgedAfterMove = await waitUntil { session.microphoneCheckedThrough >= 180 * rate }
        let choicesAfterMove = you.inputChoices
        microphone.inputDevices = [zoom.bundleID: ["built-in"]]
        let secondWait = await waitUntil { you.candidateWaits }
        coordinator.setMicrophoneMuted(true)
        coordinator.setMicrophoneMuted(false)
        you.answerCandidate()
        you.holdsCandidate = nil
        let judgedAt190 = await feed(10, you: roomNoise, through: 190, in: session)

        XCTAssertTrue(firstWait)
        XCTAssertTrue(judgedAfterMove)
        XCTAssertEqual(choicesAfterMove, [], "Zoom moved to another microphone while the capture answered")
        XCTAssertTrue(secondWait)
        XCTAssertTrue(judgedAt190)
        XCTAssertEqual(you.inputChoices, [], "the mute ended while the capture answered, so the count starts again")
        XCTAssertNil(coordinator.callCard)
        await coordinator.stop()
    }

    func testTheSwitchCardWaitsBehindACardThatRanksHigherUntilItEnds() async throws {
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")

        _ = await feed(180, you: roomNoise, through: 180, in: session)
        let switched = await waitUntil { coordinator.callCard != nil }
        let card = try XCTUnwrap(coordinator.callCard)
        hold([], after: 1)
        let callEnded = await waitUntil { if case .callEnded = coordinator.callCard { true } else { false } }
        clock += 10
        hold(holding(zoom), after: 1)
        hold(holding(zoom), after: 2)
        let cardWhenTheCallCameBack = await waitUntil { coordinator.callCard == card }
        hold([], after: 1)
        let callEndedAgain = await waitUntil { if case .callEnded = coordinator.callCard { true } else { false } }
        clock += 11
        coordinator.keepRecording()

        XCTAssertTrue(switched)
        XCTAssertTrue(callEnded, "the call-ended card shows over the switch card")
        XCTAssertTrue(cardWhenTheCallCameBack, "the switch card waited, and shows again inside its 20 s")
        XCTAssertTrue(callEndedAgain)
        XCTAssertNil(coordinator.callCard, "the switch card ended while it waited")
        await coordinator.stop()
    }

    func testAPauseDuringASwitchKeepsTheOldMicrophone() async throws {
        let hardware = meetingMicrophones(firstFrameDeadline: .seconds(5))
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")
        microphone.inputDevices = [zoom.bundleID: [FakeMicrophoneHardware.microphoneID]]
        let id = session.id

        them.push(tone(1, level: 0.3).repeated(240))
        let pending = await waitUntil { hardware.startedMicrophones.count == 2 }
        await coordinator.pause()
        try await coordinator.resume()
        let reopened = await waitUntil { hardware.startedMicrophones.count >= 3 }
        let cardAfterResume = coordinator.callCard
        let triedAgain = await waitUntil { hardware.startedMicrophones.count == 4 }
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let startsAfterStop = hardware.startedMicrophones.count

        XCTAssertTrue(pending)
        XCTAssertTrue(reopened)
        XCTAssertEqual(
            Array(hardware.startedMicrophones.prefix(3)),
            ["yeti", FakeMicrophoneHardware.microphoneID, "yeti"],
            "Pause cancels the switch, and Resume opens the first microphone"
        )
        XCTAssertNil(cardAfterResume, "a canceled switch shows no card")
        XCTAssertTrue(triedAgain, "the canceled switch ended, and the count still holds, so the rule tries again")
        XCTAssertTrue(finished)
        XCTAssertEqual(startsAfterStop, 4, "Stop ends the switch that waits, and opens no microphone")
    }

    func testASwitchGoesOnWhenAnotherDeviceConnects() async throws {
        let hardware = meetingMicrophones(firstFrameDeadline: .seconds(5))
        let (coordinator, _) = try await recordZoomCall(startChoice: "yeti")
        microphone.inputDevices = [zoom.bundleID: [FakeMicrophoneHardware.microphoneID]]

        them.push(tone(1, level: 0.3).repeated(240))
        let pending = await waitUntil { hardware.startedMicrophones.count == 2 }
        hardware.microphones.append(FakeMicrophoneHardware.Microphone(id: "display", name: "Studio Display Microphone", objectID: 76, transport: .usb))
        hardware.notify(.devices)
        hardware.silentMicrophones = []
        let switched = await waitUntil { coordinator.callCard != nil }

        XCTAssertTrue(pending)
        XCTAssertTrue(switched)
        XCTAssertEqual(coordinator.callCard, .microphoneSwitched(zoom, from: "Yeti", to: "MacBook Pro Microphone", endsAt: clock + 20))
        XCTAssertEqual(hardware.startedMicrophones, ["yeti", FakeMicrophoneHardware.microphoneID])
        await coordinator.stop()
    }

    func testASwitchThatGetsNoFirstFrameKeepsRecordingTheOldMicrophone() async throws {
        var notices: [MeetingNotice] = []
        let hardware = meetingMicrophones(firstFrameDeadline: .milliseconds(100))
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")
        microphone.inputDevices = [zoom.bundleID: [FakeMicrophoneHardware.microphoneID]]
        coordinator.onNotice = { notices.append($0) }

        them.push(tone(1, level: 0.3).repeated(240))
        let judged = await waitUntil { session.microphoneCheckedThrough >= 240 * rate }

        XCTAssertTrue(judged, "the first microphone records again after the failed switch")
        XCTAssertEqual(
            hardware.startedMicrophones,
            ["yeti", FakeMicrophoneHardware.microphoneID, FakeMicrophoneHardware.microphoneID, "yeti"],
            "both backends of the silent microphone fail, the first microphone opens again, and no switch is tried again"
        )
        XCTAssertNil(coordinator.callCard)
        XCTAssertNil(session.failedTracks[.you])
        XCTAssertEqual(notices, [], "a failed switch shows no toast, and the same microphone is no change")
        await coordinator.stop()
    }

    func testASwitchThatOpensAnotherMicrophoneRecordsNoneOfIt() async throws {
        let hardware = meetingMicrophones(firstFrameDeadline: .milliseconds(300))
        hardware.microphones.insert(FakeMicrophoneHardware.Microphone(id: "airpods", name: "AirPods Pro", objectID: 75, transport: .bluetooth), at: 1)
        hardware.levels["airpods"] = 0.9
        let (coordinator, session) = try await recordZoomCall(startChoice: "yeti")
        coordinator.updateSettings { $0.audioRetention = .sevenDays }
        microphone.inputDevices = [zoom.bundleID: [FakeMicrophoneHardware.microphoneID]]
        let id = session.id

        them.push(tone(1, level: 0.3).repeated(240))
        let attempted = await waitUntil { hardware.startedMicrophones.count == 2 }
        hardware.microphones.removeAll { $0.id == FakeMicrophoneHardware.microphoneID }
        let judged = await waitUntil { session.microphoneCheckedThrough >= 240 * rate }
        let card = coordinator.callCard
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let file = try AVAudioFile(forReading: store.audioURL(.you, for: id))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let recorded = Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))

        XCTAssertTrue(attempted)
        XCTAssertTrue(judged)
        XCTAssertEqual(
            hardware.startedMicrophones,
            ["yeti", FakeMicrophoneHardware.microphoneID, "airpods", "yeti"],
            "the fallback of the missing microphone opened AirPods, so the first microphone opens again"
        )
        XCTAssertNil(card)
        XCTAssertTrue(finished)
        XCTAssertGreaterThanOrEqual(recorded.count, 240 * rate)
        XCTAssertLessThan(recorded.map(abs).max() ?? 0, 0.25, "no AirPods audio is in the recording")
    }

    func testAClosedLidWithADisplayMovesYouToTheDisplayMicrophone() async throws {
        let hardware = FakeMicrophoneHardware()
        hardware.sampleRate = rate
        hardware.blocksPerTick = 100
        hardware.levels[FakeMicrophoneHardware.microphoneID] = 0
        hardware.microphones.append(FakeMicrophoneHardware.Microphone(id: "display", name: "Studio Display Microphone", objectID: 76, transport: .usb))
        // Each read moves the clock a little: ten seconds of zeros, and no gap between two blocks.
        @Locked var micUptime: TimeInterval = 1000
        youSource = MeetingMicCapture(
            hardwareCatalog: hardware,
            deviceMonitor: hardware,
            driverFactory: hardware,
            firstFrameDeadline: .seconds(2),
            uptime: {
                micUptime += 0.05
                return micUptime
            },
            preferredInputDeviceID: nil
        )
        var notices: [MeetingNotice] = []
        let coordinator = makeCoordinator()
        coordinator.onNotice = { notices.append($0) }
        coordinator.speechModelChanged(.parakeetV3)
        coordinator.updateSettings { $0.audioRetention = .sevenDays }
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)

        hardware.microphones.removeAll { $0.id == FakeMicrophoneHardware.microphoneID }
        let moved = await waitUntil { hardware.startedMicrophones.count == 2 }
        let delivered = hardware.deliveredBlockCount
        let fed = await waitUntil { hardware.deliveredBlockCount >= delivered + 200 }
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let file = try AVAudioFile(forReading: store.audioURL(.you, for: id))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let recorded = Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))

        XCTAssertTrue(moved, "ten seconds of exact zeros check the microphone choice again")
        XCTAssertTrue(fed)
        XCTAssertEqual(hardware.startedMicrophones, [FakeMicrophoneHardware.microphoneID, "display"])
        XCTAssertTrue(finished)
        XCTAssertGreaterThan(recorded.map(abs).max() ?? 0, 0.2, "the You track records the display microphone")
        XCTAssertEqual(notices.first, .microphoneChanged("Studio Display Microphone"))
        XCTAssertFalse(notices.contains { if case .trackFailed = $0 { true } else { false } }, "the track did not fail")
    }

    private let roomNoise: Float = 0.05

    /// "You" records the real capture on fake hardware that feeds 100 times
    /// faster than real time: "yeti" hears room noise, and the built-in
    /// microphone gives no audio.
    private func meetingMicrophones(firstFrameDeadline: DispatchTimeInterval) -> FakeMicrophoneHardware {
        let hardware = FakeMicrophoneHardware()
        hardware.sampleRate = rate
        hardware.level = roomNoise
        hardware.blocksPerTick = 100
        hardware.microphones.append(FakeMicrophoneHardware.Microphone(id: "yeti", name: "Yeti", objectID: 74, transport: .usb))
        hardware.silentMicrophones = [FakeMicrophoneHardware.microphoneID]
        youSource = MeetingMicCapture(
            hardwareCatalog: hardware,
            deviceMonitor: hardware,
            driverFactory: hardware,
            firstFrameDeadline: firstFrameDeadline,
            uptime: { 1000 },
            preferredInputDeviceID: "yeti"
        )
        return hardware
    }

    /// A recording of a Zoom call. "You" records `startChoice`, and Zoom
    /// records from "built-in".
    private func recordZoomCall(startChoice: String?) async throws -> (MeetingCoordinator, MeetingSession) {
        host.meetingInputDeviceID = startChoice
        microphone.inputDevices = [zoom.bundleID: ["built-in"]]
        you.candidates = ["built-in": MeetingInputCandidate(deviceID: "built-in", fromName: "Yeti", toName: "MacBook Air Microphone")]
        you.answersSwitch = { choice in
            choice == "built-in" ? .switched(from: "Yeti", to: "MacBook Air Microphone") : .switched(from: "MacBook Air Microphone", to: "Yeti")
        }
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        await coordinator.recordOfferedCall()
        return (coordinator, try XCTUnwrap(coordinator.live))
    }

    /// `seconds` more of "You" at `level`, and speech on "Them". True when
    /// the microphone check judged "You" through `through` seconds.
    private func feed(_ seconds: Int, you level: Float, through: Int, in session: MeetingSession) async -> Bool {
        you.push(level == 0 ? silence(Double(seconds)) : tone(1, level: level).repeated(seconds))
        them.push(tone(1, level: 0.3).repeated(seconds))
        return await waitUntil { session.microphoneCheckedThrough >= through * rate }
    }

    // MARK: - Continue Recording

    func testContinueRecordingOfAMeetingWithAnOldSummaryShowsTheTranscriptChanged() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        await coordinator.stop()
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }
        // A summary written before summary sources were stored.
        try FileManager.default.removeItem(at: store.folder(for: id).appendingPathComponent("summary-source.json"))
        let sourceBefore = await coordinator.summarySource(of: id)

        clock += 600
        try await coordinator.continueRecording(id)
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let after = try await coordinator.transcript(of: id)
        let source = await coordinator.summarySource(of: id)
        let notes = try await store.savedNotes(of: id)

        XCTAssertTrue(summarized)
        XCTAssertNil(sourceBefore)
        XCTAssertTrue(finished)
        XCTAssertEqual(after.map(\.text), [longSentence, "We add the budget numbers next week."])
        XCTAssertEqual(source?.changes(notes: notes, transcript: after).message, "The transcript changed after this summary.")
        XCTAssertEqual(source?.written, [], "no line of the old summary counts as written by the model")
    }

    func testContinueRecordingAddsNewLinesAfterTheOldOnesAndKeepsTheSummary() async throws {
        // "You" repeats "Them": on headphones that is a reply, not an echo.
        useWords([0.3: longSentence, 0.5: longSentence, 0.4: "We add the budget numbers next week."])
        speechlessLimit = 12
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: tone(2.5, level: 0.5) + silence(0.5))
        _ = await coordinator.notesDrafts.open(id)
        coordinator.notesDrafts.edit(id, markdown: "Book the room", base: "", ended: true)
        await coordinator.stop()
        let summarized = await waitUntil { coordinator.record(id)?.status == .done }
        let before = try await coordinator.transcript(of: id)
        let summary = try await store.savedSummary(of: id)
        let edited = try XCTUnwrap(summary) + "\n- Book the room by Friday"
        let requestsBefore = await summaryModel.kinds.filter { $0 != .searchWords }

        clock += 3_600
        callOnSpeakers = true
        // Typed just before the start, and not saved yet.
        coordinator.summaryDrafts.open(id)
        _ = await waitUntil { coordinator.summaryDrafts.text(id) != nil }
        _ = coordinator.editSummary(id, markdown: edited, base: try XCTUnwrap(summary), ended: false)
        let offered = try XCTUnwrap(coordinator.record(id))
        XCTAssertTrue(coordinator.canOffer(offered))
        XCTAssertTrue(coordinator.canContinue(offered))
        try await coordinator.continueRecording(id)
        let live = try XCTUnwrap(coordinator.live)
        // 13 s from the meeting start, but 10 s of this recording.
        record(you: silence(10), them: silence(10))
        try await Task.sleep(for: .milliseconds(200))
        let cardAfterSilence = coordinator.callCard
        // On speakers, a "You" line shows once the call track is heard past it.
        record(you: tone(2.5, level: 0.4) + silence(9.5), them: silence(12))
        let shown = await waitUntil { live.lines.count == 3 }
        let liveLines = live.lines.map(\.text)
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let after = try await coordinator.transcript(of: id)
        let record = try XCTUnwrap(coordinator.record(id))
        let summaryAfter = try await store.savedSummary(of: id)
        let requestsAfter = await summaryModel.kinds.filter { $0 != .searchWords }
        let source = await coordinator.summarySource(of: id)
        let notice = source?.changes(notes: coordinator.notesDrafts.texts[id] ?? "", transcript: after).message

        XCTAssertTrue(summarized)
        XCTAssertEqual(before.map(\.text), [longSentence, longSentence])
        XCTAssertEqual(live.id, id, "the recording continues the same meeting")
        XCTAssertNil(cardAfterSilence, "the time with no speech counts from the continuation")
        XCTAssertTrue(shown)
        XCTAssertEqual(liveLines, [longSentence, longSentence, "We add the budget numbers next week."], "the live transcript shows the earlier lines, then the new one")
        XCTAssertTrue(finished)
        XCTAssertEqual(after.map(\.id).prefix(2), before.map(\.id)[...], "the earlier lines stay, also the reply that repeats the call")
        XCTAssertEqual(after.map(\.text), [longSentence, longSentence, "We add the budget numbers next week."])
        XCTAssertGreaterThanOrEqual(after[2].audioStart, record.recordingStart)
        XCTAssertEqual(record.recordingStart, 3 * rate)
        XCTAssertEqual(summaryAfter, edited, "the start saves the summary edit, and the summary stays")
        XCTAssertEqual(requestsAfter, requestsBefore, "no summary runs by itself")
        XCTAssertEqual(notice, "The transcript changed after this summary.")
        XCTAssertEqual(try XCTUnwrap(record.meetingLength), 25, accuracy: 0.01, "the hour between the two recordings does not count")
        XCTAssertEqual(recordingEvents, ["started none", "ended", "started menu", "ended"])
    }

    func testContinueRecordingAppendsToTheKeptAudioAndKeepsTheEarlierLines() async throws {
        useWords([0.3: longSentence, 0.5: "Them speaks here.", 0.4: "Thursday at three works for us."])
        callOnSpeakers = true
        let first = makeCoordinator()
        first.updateSettings { $0.audioRetention = .sevenDays }
        first.speechModelChanged(.parakeetV3)
        try await first.startMeeting(source: .manual)
        let id = try XCTUnwrap(first.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: tone(2.5, level: 0.5) + silence(0.5))
        await first.stop()
        let summarized = await waitUntil { first.record(id)?.status == .done }
        let lines = try await first.transcript(of: id)
        let youLine = try XCTUnwrap(lines.first { $0.track == .you })
        let themLine = try XCTUnwrap(lines.first { $0.track == .them })
        try await first.editTranscript(id, texts: [youLine.id: "We ship on Friday.", themLine.id: ""], deleteEmpty: true)
        // A call end in the "You" tone, whose cut did not reach the files.
        let cut = 36_000
        _ = try await store.update(id) { $0.transcriptEnd = cut }
        let youKept = try MeetingAudioFileReader.samples(at: store.audioURL(.you, for: id), range: 0 ..< cut)

        callOnSpeakers = false
        you = PushSource()
        them = PushSource()
        let coordinator = makeCoordinator()
        await coordinator.start()
        coordinator.speechModelChanged(.parakeetV3)
        clock += 600
        try await coordinator.continueRecording(id)
        let youAtStart = try MeetingAudioFileReader.samples(at: store.audioURL(.you, for: id))
        let themLength = try MeetingAudioFileReader.sampleCount(at: store.audioURL(.them, for: id))
        // Now on headphones, but the earlier part played on speakers: "You"
        // saying what "Them" says is still an echo.
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: tone(2.5, level: 0.4) + silence(0.5))
        await coordinator.stop()
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let after = try await coordinator.transcript(of: id)
        let record = try XCTUnwrap(coordinator.record(id))
        let youAfter = try MeetingAudioFileReader.samples(at: store.audioURL(.you, for: id))

        XCTAssertTrue(summarized)
        XCTAssertEqual(Array(youAtStart.prefix(cut)), youKept, "the earlier audio stays as it was")
        XCTAssertEqual(youAtStart.count, 3 * rate, "the files reach the old end")
        XCTAssertTrue(youAtStart.dropFirst(cut).allSatisfy { $0 == 0 }, "the talk after the call end goes")
        XCTAssertEqual(themLength, 3 * rate)
        XCTAssertTrue(finished)
        XCTAssertEqual(after.map(\.text), ["We ship on Friday.", "Thursday at three works for us."])
        XCTAssertEqual(after.last?.track, .them)
        XCTAssertEqual(record.callPlayedOnSpeakers, true, "one echo rule covers the whole meeting when it is transcribed again")
        XCTAssertEqual(record.audioStart, 0)
        XCTAssertEqual(record.recordingStart, 3 * rate)
        XCTAssertEqual(youAfter.count, 6 * rate, "the new audio follows the earlier audio in the same file")
        XCTAssertEqual(Array(youAfter.prefix(cut)), youKept)
        XCTAssertTrue(coordinator.canTranscribeAgain(record))
    }

    func testAContinuationThatCannotStartLeavesTheMeetingAsItWas() async throws {
        useWords([0.3: longSentence, 0.5: "Them speaks here."])
        let first = makeCoordinator()
        first.updateSettings { $0.audioRetention = .sevenDays }
        first.speechModelChanged(.parakeetV3)
        try await first.startMeeting(source: .manual)
        let id = try XCTUnwrap(first.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: tone(2.5, level: 0.5) + silence(0.5))
        await first.stop()
        let summarized = await waitUntil { first.record(id)?.status == .done }
        // A call track that ends early: the start makes it as long as the other.
        try MeetingAudioFileWriter.truncate(at: store.audioURL(.them, for: id), toSamples: 2 * rate)
        let recordBefore = try XCTUnwrap(first.record(id))
        let linesBefore = try await first.transcript(of: id)
        let audioBefore = try MeetingAudioFileReader.samples(at: store.audioURL(.them, for: id))

        clock += 600
        you.failsToStart = true
        them.failsToStart = true
        var failed = false
        do {
            try await first.continueRecording(id)
        } catch {
            failed = true
        }
        let recordAfter = try XCTUnwrap(first.record(id))
        let savedAfter = await store.record(id)
        let linesAfter = try await first.transcript(of: id)
        let audioAfter = try MeetingAudioFileReader.samples(at: store.audioURL(.them, for: id))

        XCTAssertTrue(summarized)
        XCTAssertTrue(failed)
        XCTAssertEqual(you.startCount, 2, "the start failed at the recorder, after the audio was readied")
        XCTAssertNil(first.live)
        XCTAssertEqual(recordAfter, recordBefore)
        XCTAssertEqual(savedAfter, recordBefore, "the record on disk goes back")
        XCTAssertEqual(linesAfter, linesBefore)
        XCTAssertEqual(audioAfter, audioBefore, "the audio goes back to its length")
        XCTAssertTrue(first.canContinue(recordAfter))
    }

    func testQuitDuringAContinuationKeepsTheEarlierPart() async throws {
        useWords([0.3: longSentence, 0.4: "We add the budget numbers next week."])
        let first = makeCoordinator()
        first.speechModelChanged(.parakeetV3)
        try await first.startMeeting(source: .manual)
        let id = try XCTUnwrap(first.live?.id)
        record(you: tone(2.5, level: 0.3) + silence(0.5), them: silence(3))
        // Stopped while paused: the pause runs to the end.
        await first.pause()
        clock += 300
        await first.stop()
        let summarized = await waitUntil { first.record(id)?.status == .done }
        let firstLines = try await first.transcript(of: id)
        let line = try XCTUnwrap(firstLines.first)
        try await first.editTranscript(id, texts: [line.id: "We ship on Friday."], deleteEmpty: true)
        let summaryBefore = try await store.savedSummary(of: id)

        clock += 3_600
        try await first.continueRecording(id)
        record(you: tone(2.5, level: 0.4) + silence(0.5), them: silence(3))
        let pushed = await waitUntil { (try? MeetingAudioFileReader.sampleCount(at: self.store.audioURL(.you, for: id))) == 3 * rate }
        await first.stopForQuit()

        you = PushSource()
        them = PushSource()
        let coordinator = makeCoordinator()
        await coordinator.start()
        coordinator.speechModelChanged(.parakeetV3)
        let recovered = try XCTUnwrap(coordinator.record(id))
        coordinator.finishTranscript(id)
        let finished = await waitUntil { coordinator.record(id)?.status == .done }
        let after = try await coordinator.transcript(of: id)
        let record = try XCTUnwrap(coordinator.record(id))
        let summaryAfter = try await store.savedSummary(of: id)
        let newLine = try XCTUnwrap(after.last)
        let newLineTime = MeetingTimeline(pauses: record.pauses).wallSeconds(forSample: newLine.audioStart)

        XCTAssertTrue(summarized)
        XCTAssertTrue(pushed)
        XCTAssertEqual(recovered.status, .notTranscribed)
        XCTAssertEqual(recovered.audioStart, 3 * rate, "the continuation found no audio and started new files")
        XCTAssertTrue(finished)
        XCTAssertEqual(after.map(\.text), ["We ship on Friday.", "We add the budget numbers next week."], "Finish Transcript keeps the edited earlier line")
        XCTAssertEqual(summaryAfter, summaryBefore)
        XCTAssertEqual(newLineTime, 3_903, accuracy: 0.5, "the new line shows after the pause and the hour between the recordings")
        XCTAssertEqual(try XCTUnwrap(record.meetingLength), 306, accuracy: 0.5, "the length keeps the pause and leaves out the hour between")
        XCTAssertFalse(coordinator.hasPlayableAudio(record), "the new files do not cover the earlier part")
    }

    private static let indexMarker = "zanzibarquokka"

    private var indexFile: URL {
        store.rootDirectory.appendingPathComponent("meetings-index.sqlite")
    }

    /// Nil when the file cannot be read.
    private func indexFileHolds(_ word: String) -> Bool? {
        guard let bytes = try? Data(contentsOf: indexFile) else { return nil }
        return bytes.range(of: Data(word.utf8)) != nil
    }

    /// A meeting that ended `days` days before the clock, with 3 s of audio:
    /// one sentence at the default level, no words at a level the engine does
    /// not know.
    private func finishedMeeting(status: MeetingStatus, endedDaysAgo days: Double, level: Float = 0.3) async throws -> MeetingRecord {
        let end = clock.addingTimeInterval(-days * 24 * 60 * 60)
        var meeting = MeetingRecord(title: "Design sync", startedAt: end.addingTimeInterval(-1_800), tracks: [.you], status: status, templateID: "general")
        meeting.endedAt = end
        try await store.create(meeting)
        let writer = try MeetingAudioFileWriter(url: store.audioURL(.you, for: meeting.id))
        try writer.append(tone(2.5, level: level) + silence(0.5))
        try writer.close()
        return meeting
    }

    /// A meeting with a final transcript: these lines, one every 15 s from
    /// 0:15, and no audio.
    private func transcribedMeeting(status: MeetingStatus = .done, daysAgo: Int = 0, _ lines: [(MeetingTrack, String)] = releaseLines) async throws -> MeetingRecord {
        var meeting = MeetingRecord(title: "Release sync", startedAt: clock.addingTimeInterval(-3_600 - Double(daysAgo) * 86_400), tracks: [.you, .them], status: status, templateID: "general")
        meeting.endedAt = clock.addingTimeInterval(-1_800)
        try await store.create(meeting)
        for (index, line) in lines.enumerated() {
            let start = (index + 1) * 15 * MeetingAudioFormat.sampleRate
            try await store.appendSegment(MeetingSegment(id: UUID(), track: line.0, audioStart: start, audioEnd: start + 5 * MeetingAudioFormat.sampleRate, text: line.1), to: meeting.id)
        }
        return meeting
    }

    /// With no `text`, the answer has no sentence.
    private func savedAnswer(_ text: String?, about meeting: MeetingRecord, from segments: [MeetingSegment]) -> MeetingSavedAnswer {
        let submission = MeetingAskSubmission(meetingID: meeting.id, request: .question("When do we ship?"), segments: segments, record: meeting, notes: "", cutoff: nil, engine: .localModel)
        let sentences = text.map { [MeetingAnswer.Sentence(text: $0, cite: nil, start: .sameLine)] } ?? []
        return MeetingSavedAnswer(submission, answer: MeetingAnswer(sentences: sentences), date: clock)
    }

    /// `count` lines of 20 words, "Point 7. and so on and so on ...", with
    /// `line` of the user as line `position`.
    private static func longTalk(_ count: Int, saying line: String? = nil, at position: Int = 0) -> [(MeetingTrack, String)] {
        (1 ... count).map { number in
            if let line, number == position { return (.you, line) }
            return (.them, "Point \(number)." + String(repeating: " and so on", count: 6))
        }
    }

    /// The numbers of the `longTalk` lines in a request.
    private static func points(in input: String) -> [Int] {
        input.matches(of: /Others: Point (\d+)\./).compactMap { Int($0.output.1) }
    }

    /// An automatic recording whose call sends sound until 8 s, then none: a
    /// line from 0 s and a line from 8 s show. The engines need their words
    /// before `coordinator` is made.
    private func recordPastASilentCallEnd(_ coordinator: MeetingCoordinator) async throws -> MeetingSession {
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        await startAutomatically(coordinator)
        let session = try XCTUnwrap(coordinator.live)
        record(you: tone(2.5, level: 0.3) + silence(5.5), them: silence(8))
        hold(holding(zoom), after: 8)
        hold([MicrophoneUser(app: zoom, runsOutput: false)])
        record(you: tone(2.5, level: 0.5) + silence(9.5), them: silence(12))
        hold([MicrophoneUser(app: zoom, runsOutput: false)], after: 12)
        let shown = await waitUntil { session.transcript.lines.count == 2 }
        XCTAssertTrue(shown)
        return session
    }

    /// The call stays silent until the watch ends it where its sound
    /// stopped; true once the countdown shows.
    private func endSilentCall(_ coordinator: MeetingCoordinator) async -> Bool {
        clock += MeetingCallWatch.silentCallLimit
        hold([MicrophoneUser(app: zoom, runsOutput: false)], after: MeetingCallWatch.silentCallLimit)
        return await waitUntil {
            if case .callEnded(_, silent: true, _, .some) = coordinator.callCard { true } else { false }
        }
    }

    /// A manual recording named `title` with silent tracks stops while its
    /// folder is read-only, so the store cannot write its end.
    private func stopWithAReadOnlyFolder(_ coordinator: MeetingCoordinator, title: String) async throws -> UUID {
        try await coordinator.startMeeting(source: .manual)
        let id = try XCTUnwrap(coordinator.live?.id)
        try await coordinator.rename(id, to: title)
        record(you: silence(3), them: silence(3))
        try makeReadOnly(id)
        await coordinator.stop()
        return id
    }

    /// The record as the next launch reads it: from the disk, with a store
    /// of its own.
    private func recordOnDisk(_ id: UUID) async throws -> MeetingRecord? {
        try await MeetingStore(rootDirectory: root.appendingPathComponent("meetings", isDirectory: true)).savedRecord(id)
    }

    /// The meeting folder takes no new file, so each atomic write in it
    /// fails. The audio files that are open keep their writes.
    private func makeReadOnly(_ id: UUID) throws {
        let folder = store.folder(for: id)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    }

    private func makeWritable(_ id: UUID) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.folder(for: id).path)
    }

    /// The start of the call track waits for the signal, as the first one on
    /// a Mac waits until the user answers macOS. The limit ends the test of an
    /// app that waits for the answer.
    private func askAboutSystemAudio() -> DispatchSemaphore {
        let answer = DispatchSemaphore(value: 0)
        them.whileStarting = { _ = answer.wait(timeout: .now() + 30) }
        return answer
    }

    /// Records the same length of audio on both tracks, and the clock moves
    /// with it.
    private func record(you youSamples: [Float], them themSamples: [Float]) {
        precondition(youSamples.count == themSamples.count)
        push(you: youSamples, them: themSamples)
        clock += Double(youSamples.count) / Double(rate)
    }

    /// Both tracks give their first audio at once, as in a recording. A track
    /// that starts later adds no line before the lines already shown.
    private func push(you youSamples: [Float], them themSamples: [Float]) {
        them.push(Array(themSamples.prefix(rate / 10)))
        you.push(youSamples)
        them.push(Array(themSamples.dropFirst(rate / 10)))
    }

    /// The meeting engines write `words` for a tone of each level.
    private func useWords(_ words: [Float: String]) {
        engine = WordEngine(words: words)
        transcriptEngine = WordEngine(words: words)
    }

    /// A started coordinator whose summary model is the API endpoint of
    /// Settings: the app's own model and client, and `ChatEndpoint` replies.
    private func useAPIEndpoint(_ address: String, key: String, model: String) async throws -> MeetingCoordinator {
        let url = try XCTUnwrap(URL(string: address))
        let settings = MeetingSettingsStore(userDefaults: defaults)
        let client = ChatCompletionClient(session: URLSession(configuration: StubURLProtocol.sessionConfiguration()))
        apiSummaryModel = APIEndpointMeetingSummaryModel(client: client) {
            APIEndpointSummarySetup(settings: settings.load(), endpointURL: url, apiKey: key)
        }
        let coordinator = makeCoordinator()
        await coordinator.start()
        coordinator.updateSettings {
            $0.summaryModel = .apiEndpoint
            $0.apiSummaryModelID = model
            $0.apiSummaryAgreedHost = url.host
        }
        return coordinator
    }

    /// Asks as the meeting page asks: from its transcript and its notes.
    @discardableResult
    private func ask(_ question: String, about id: UUID, in coordinator: MeetingCoordinator) async throws -> Bool {
        let record = try XCTUnwrap(coordinator.record(id))
        return coordinator.asks.ask(
            .question(question),
            about: record,
            segments: try await coordinator.transcript(of: id),
            notes: try await coordinator.notes(of: id)
        )
    }

    /// Try Again of the meeting page, which asks over the meeting as it is now.
    @discardableResult
    private func tryAgain(_ id: UUID, in coordinator: MeetingCoordinator) async throws -> Bool {
        let record = try XCTUnwrap(coordinator.record(id))
        let segments = try await coordinator.transcript(of: id)
        let notes = try await coordinator.notes(of: id)
        return await coordinator.asks.tryAgain(id) { coordinator.asks.ask($0, about: record, segments: segments, notes: notes) }
    }

    /// The question in the request of an Ask.
    private func askedQuestion(_ input: String) -> String {
        String(input.components(separatedBy: "Question: ").last?.prefix { $0 != "\n" } ?? "")
    }

    /// The meeting_started and meeting_ended events in order, with the
    /// `continued` value of each start.
    private var recordingEvents: [String] {
        analytics.trackedEvents.compactMap { event in
            switch event.name {
            case "meeting_started":
                guard case let .label(continued)? = event.props["continued"] else { return "started" }
                return "started \(continued)"
            case "meeting_ended":
                return "ended"
            default:
                return nil
            }
        }
    }

    /// An event of the Work calendar that starts `seconds` from now, with the
    /// user and `people` invited.
    private func calendarEvent(
        _ title: String,
        in seconds: TimeInterval,
        minutes: Double = 30,
        link: String? = nil,
        people: [String] = [],
        seriesID: String? = nil
    ) -> MeetingEvent {
        let start = clock.addingTimeInterval(seconds)
        return MeetingEvent(
            id: MeetingEventID(identifier: title, start: start),
            seriesID: seriesID,
            calendarID: "work",
            title: title,
            end: start.addingTimeInterval(minutes * 60),
            isAllDay: false,
            isDeclined: false,
            attendees: [MeetingAttendee(name: "Kishan", email: nil, isMe: true)] + people.map { MeetingAttendee(name: $0, email: nil, isMe: false) },
            location: nil,
            callLink: link.flatMap { MeetingCallLink.find(in: [$0]) }
        )
    }

    /// Notes typed on the page of `event`, which then closes. Returns the
    /// planned record that keeps them.
    private func typeNotes(_ notes: String, before event: MeetingEvent, in coordinator: MeetingCoordinator) async throws -> UUID {
        try await coordinator.openEvent(event)
        let planned = try XCTUnwrap(coordinator.openMeetingID)
        _ = await coordinator.notesDrafts.open(planned)
        coordinator.notesDrafts.edit(planned, markdown: notes, base: "", ended: true)
        coordinator.notesDrafts.close(planned)
        coordinator.openMeetingID = nil
        await coordinator.unplan(planned)
        return planned
    }

    /// Record Automatically, then a Zoom call that holds the microphone for 2 s.
    private func startAutomatically(_ coordinator: MeetingCoordinator) async {
        coordinator.chooseCallStartAction(.recordAutomatically)
        hold(holding(zoom))
        hold(holding(zoom), after: 2)
        let started = await waitUntil { coordinator.live != nil }
        XCTAssertTrue(started, "Record Automatically starts the recording")
    }

    /// A Zoom call records, the Mac sleeps for a minute, and the call goes
    /// on after the wake: the user gets one offer card or one new recording.
    private func assertTheCallAfterAWake(_ action: MeetingCallStartAction, letsGoAtTheSleep: Bool, line: UInt = #line) async throws {
        let coordinator = makeCoordinator()
        coordinator.speechModelChanged(.parakeetV3)
        await coordinator.start()
        if action == .ask {
            hold(holding(zoom))
            hold(holding(zoom), after: 2)
            await coordinator.recordOfferedCall()
        } else {
            await startAutomatically(coordinator)
        }
        let first = try XCTUnwrap(coordinator.live?.id, line: line)
        you.push(tone(2.5, level: 0.3) + silence(0.5))

        await coordinator.systemWillSleep()
        uptime += 60
        if letsGoAtTheSleep {
            hold([])
            let read = await wakeAndRead(coordinator)
            hold(holding(zoom))
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(read, line: line)
            XCTAssertNil(coordinator.callCard, "a call that took the microphone again waits for its delay", line: line)
            XCTAssertEqual(coordinator.meetings.count, 1, line: line)
            hold(holding(zoom), after: 2)
        } else {
            coordinator.systemDidWake()
        }
        let answered = await waitUntil {
            switch action {
            case .ask:
                if case .offer(zoom, _, _) = coordinator.callCard { true } else { false }
            case .recordAutomatically:
                coordinator.live.map { $0.id != first } ?? false
            case .doNothing:
                false
            }
        }
        if action == .ask {
            coordinator.declineOffer()
        }
        hold(holding(zoom), after: 2)
        hold(holding(zoom), after: 2)
        try await Task.sleep(for: .milliseconds(100))
        let firstFinished = await waitUntil { coordinator.record(first)?.status == .done }

        XCTAssertTrue(answered, "after the wake the call that goes on gets \(action == .ask ? "the offer card" : "a new recording"), not \(String(describing: coordinator.callCard))", line: line)
        let showsTheCancelCard = if case .startedAutomatically(zoom, _) = coordinator.callCard { true } else { false }
        XCTAssertTrue(action == .ask ? coordinator.callCard == nil : showsTheCancelCard, "one card, not \(String(describing: coordinator.callCard))", line: line)
        XCTAssertEqual(coordinator.meetings.count, action == .ask ? 1 : 2, "one new recording at most", line: line)
        XCTAssertTrue(firstFinished, "the recording that the sleep stopped keeps its transcript", line: line)
        await coordinator.stop()
    }

    /// Wakes the coordinator with the screen unlocked, and waits for the
    /// first read of the call apps after it.
    private func wakeAndRead(_ coordinator: MeetingCoordinator) async -> Bool {
        var reads = 0
        microphone.onRead = { reads += 1 }
        coordinator.systemDidWake()
        let read = await waitUntil { reads > 0 }
        microphone.onRead = nil
        return read
    }

    /// The meetings of the "stopped because the Mac went to sleep" notices.
    private func sleepNotices(_ notices: [MeetingNotice]) -> [UUID] {
        notices.compactMap { if case let .stoppedBySleep(id) = $0 { id } else { nil } }
    }

    /// The props of the last event with this name.
    private func event(_ name: String) -> [String: AnalyticsValue]? {
        analytics.trackedEvents.last { $0.name == name }?.props
    }

    /// The summary and the notes share `MarkdownTextEditor`; the transcript has its own text view.
    func testTheFindItemOfTheAppMenuOpensTheFindBarOfTheEditorsAndTheTranscript() async throws {
        let find = try XCTUnwrap(Self.menuItem(in: NSApp.mainMenu, key: "f", modifiers: .command), "no menu item has ⌘F")
        let action = try XCTUnwrap(find.action)
        let views: [(String, AnyView)] = [
            ("Markdown editor", AnyView(MarkdownTextEditor(markdown: "- Bring the Ibex badge\n", documentID: "notes", isEditable: true))),
            ("transcript", AnyView(MeetingTranscriptView(
                lines: [MeetingTranscriptLine(id: UUID(), time: "00:05", kind: .speech(speaker: nil), text: "The Ibex badge is ready.")],
                hasSpeakers: false,
                isEditable: true
            ))),
        ]
        for (name, view) in views {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: view.frame(width: 480, height: 320))
            // The editor turns the find bar on in a layout pass after its text view appears.
            let ready = await waitUntil {
                window.contentView?.layoutSubtreeIfNeeded()
                return Self.textViews(in: window.contentView).first?.usesFindBar == true
            }
            XCTAssertTrue(ready, "the \(name) uses no find bar")
            let textView = try XCTUnwrap(Self.textViews(in: window.contentView).first, "no text view in the \(name)")
            let container = try XCTUnwrap(textView.enclosingScrollView, "no scroll view around the \(name)")
            XCTAssertFalse(container.isFindBarVisible, name)
            XCTAssertTrue(textView.validateUserInterfaceItem(find), "the \(name) turns Find off")

            XCTAssertTrue(NSApp.sendAction(action, to: textView, from: find), name)

            XCTAssertTrue(container.isFindBarVisible, "the find bar of the \(name)")
        }
    }

    func testAFinishedPageStartsNoCursorBeforeAClick() async throws {
        let meeting = try await transcribedMeeting()
        try await store.saveSummary("## Overview\nThe team agreed to ship on Friday.\n\n## Decisions\n- Ship on Friday", for: meeting.id)
        try await store.saveNotes("Ask Priya about the budget.", for: meeting.id)
        let app = try FlowApp(self)
        await app.launch()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let policy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(policy) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        let texts: [MeetingTab: String] = [.summary: "The team agreed to ship on Friday.", .notes: "Ask Priya about the budget.", .transcript: releaseLines[releaseLines.count - 1].1]
        for tab in [MeetingTab.summary, .notes, .transcript] {
            let expected = try XCTUnwrap(texts[tab])
            coordinator.openMeetingTab = tab
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: MeetingPage(meetings: coordinator, appState: app.appState, id: meeting.id).frame(width: 640, height: 620))
            window.makeKeyAndOrderFront(nil)
            let shown = await waitUntil {
                window.contentView?.layoutSubtreeIfNeeded()
                return window.isKeyWindow && Self.textViews(in: window.contentView).contains { $0.isEditable && $0.string.contains(expected) }
            }
            XCTAssertTrue(shown, "\(tab)")
            // Time for AppKit to start a cursor in a text without the focus.
            try await Task.sleep(for: .seconds(1))
            let editable = Self.textViews(in: window.contentView).filter(\.isEditable)
            let title = try XCTUnwrap(editable.first { $0 is TitleTextView }, "\(tab)")
            let body = try XCTUnwrap(editable.first { $0.string.contains(expected) }, "\(tab)")

            XCTAssertEqual(Self.blinkingCursors(in: editable).filter { $0.window?.firstResponder !== $0 }.map { "\(type(of: $0))" }, [], "no cursor blinks in a text without the focus: \(tab)")

            for text in [title, body] {
                window.makeFirstResponder(text)
                let visible = await waitUntil { Self.cursor(of: text).map { !$0.isHidden && $0.frame.height > 0 } ?? false }
                XCTAssertTrue(visible, "a click shows the cursor: \(tab) \(type(of: text))")
                let letter = (text.string as NSString).rangeOfCharacter(from: .letters, options: .backwards)
                let end = try XCTUnwrap(letter.location == NSNotFound ? nil : NSMaxRange(letter), "\(tab) \(type(of: text))")
                text.setSelectedRange(NSRange(location: end, length: 0))
                try await Task.sleep(for: .seconds(0.3))
                let start = Self.cursor(of: text)?.frame.minX ?? 0
                text.insertText("W", replacementRange: text.selectedRange())
                let moved = await waitUntil { (Self.cursor(of: text)?.frame.minX ?? 0) > start }
                XCTAssertTrue(moved, "the cursor moves after a key: \(tab) \(type(of: text))")
                XCTAssertEqual(text.selectedRange().location, end + 1, "\(tab) \(type(of: text))")
            }
            window.makeFirstResponder(nil)
            window.contentView = nil
            let closed = await waitUntil { coordinator.pageOnScreen == nil }
            XCTAssertTrue(closed, "\(tab)")
            await coordinator.textSaves.finish(meeting.id)
            await coordinator.indexWrites?.value
        }
        let notes = try await store.savedNotes(of: meeting.id)
        let summary = try await store.savedSummary(of: meeting.id)

        XCTAssertFalse(coordinator.textSaves.hasFailures)
        XCTAssertTrue(notes.contains("budgetW"), notes)
        XCTAssertTrue(summary?.contains("FridayW") == true, summary ?? "")
    }

    func testClosingTheFindBarKeepsTheFocusInTheText() async throws {
        let meeting = try await transcribedMeeting()
        try await store.saveSummary("## Overview\nThe team agreed to ship on Friday.", for: meeting.id)
        try await store.saveNotes("Ask Priya about the budget.", for: meeting.id)
        let app = try FlowApp(self)
        await app.launch()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let find = try XCTUnwrap(Self.menuItem(in: NSApp.mainMenu, key: "f", modifiers: .command))

        let texts: [(MeetingTab, String)] = [(.summary, "The team agreed to ship on Friday."), (.notes, "Ask Priya about the budget."), (.transcript, releaseLines[releaseLines.count - 1].1)]
        for (tab, expected) in texts {
            coordinator.openMeetingTab = tab
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 620), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: MeetingPage(meetings: coordinator, appState: app.appState, id: meeting.id).frame(width: 640, height: 620))
            window.makeKeyAndOrderFront(nil)
            let ready = await waitUntil {
                window.contentView?.layoutSubtreeIfNeeded()
                return Self.textViews(in: window.contentView).contains { $0.isEditable && $0.usesFindBar && $0.string.contains(expected) }
            }
            XCTAssertTrue(ready, "\(tab) shows its text")
            let text = try XCTUnwrap(Self.textViews(in: window.contentView).first { $0.isEditable && $0.string.contains(expected) })
            let container = try XCTUnwrap(text.enclosingScrollView)

            for close in ["Done", "Esc"] {
                XCTAssertTrue(window.makeFirstResponder(text))
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(find.action), to: text, from: find))
                let shown = await waitUntil { container.isFindBarVisible && window.firstResponder !== text }
                XCTAssertTrue(shown, "\(tab): the find field has the focus")
                if close == "Done" {
                    let done = try XCTUnwrap(Self.buttons(in: container.findBarView).first { $0.title == "Done" }, "\(tab): the find bar has a Done button")
                    done.performClick(nil)
                } else {
                    window.firstResponder?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                }
                let closed = await waitUntil { !container.isFindBarVisible }

                XCTAssertTrue(closed, "\(tab) \(close)")
                XCTAssertTrue(window.firstResponder === text, "\(tab) \(close) gives the focus to \(String(describing: window.firstResponder))")
            }
        }
    }

    /// A meeting with too little speech gets notes later, and Regenerate fails.
    func testAFailedSummaryNamesOnlyTheTextsThatTheMeetingHas() async throws {
        let silent = try await transcribedMeeting(status: .noSpeech, [])
        let talked = try await transcribedMeeting()
        let noNotes = try await transcribedMeeting()
        for meeting in [silent, talked] {
            try await store.saveNotes("Ask Priya about the budget.", for: meeting.id)
        }
        await summaryModel.fail(with: .modelError)
        let app = try FlowApp(self)
        await app.launch()
        let coordinator = makeCoordinator()
        await coordinator.start()

        let saved: [(MeetingRecord, String)] = [
            (silent, "Your notes are saved."),
            (talked, "Your transcript and notes are saved."),
            (noNotes, "Your transcript is saved."),
        ]
        for (meeting, expected) in saved {
            await coordinator.regenerate(meeting.id)
            let failed = await waitUntil { coordinator.record(meeting.id)?.status == .summaryFailed }
            XCTAssertTrue(failed, expected)
            coordinator.openMeetingTab = .summary
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = NSHostingView(rootView: MeetingPage(meetings: coordinator, appState: app.appState, id: meeting.id).frame(width: 640, height: 620))
            window.orderBack(nil)
            var text = ""
            var recognitionError: Error?
            let shown = await waitUntil {
                window.contentView?.layoutSubtreeIfNeeded()
                do {
                    text = try Self.drawnText(of: window.contentView)
                } catch {
                    recognitionError = error
                    return true
                }
                return text.contains("saved")
            }
            if let recognitionError {
                throw XCTSkip("Vision cannot read text on this Mac: \(recognitionError)")
            }

            XCTAssertTrue(shown, text)
            XCTAssertTrue(text.contains(expected), "\(expected) in \(text)")
            for (_, other) in saved where other != expected {
                XCTAssertFalse(text.contains(other), "\(other) in \(text)")
            }
        }
    }

    /// The page is open when the answer comes, in a window with a minimum size as the main window has.
    func testAnAnswerThatThePageHasRoomForShowsWhole() async throws {
        let meeting = try await transcribedMeeting()
        await summaryModel.answerQuestions(with: ["""
        - We ship the Android release on Thursday [00:45].
        - Priya owns the pricing page copy for the launch [01:00].
        - Legal still has to approve the pricing copy [01:15].
        - The design review moved to Monday afternoon [00:30].
        """])
        let app = try FlowApp(self)
        await app.launch()
        let coordinator = makeCoordinator()
        await coordinator.start()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 571, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: MeetingPage(meetings: coordinator, appState: app.appState, id: meeting.id).frame(minWidth: 571, minHeight: 620))
        window.contentView?.layoutSubtreeIfNeeded()

        try await ask("What did we decide?", about: meeting.id, in: coordinator)
        let answered = await waitUntil { coordinator.asks.answers[meeting.id] != nil }
        // The run loop measures the changed page, as in a window on the screen. A layout pass that comes before it measures in another order.
        try await Task.sleep(for: .milliseconds(100))
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertTrue(answered)
        let text = try XCTUnwrap(Self.textViews(in: window.contentView).first { $0.string.contains("Android release") })
        XCTAssertGreaterThan(text.bounds.height, 0)
        XCTAssertTrue(text.visibleRect.contains(text.bounds), "the card cuts an answer of four lines: \(text.visibleRect) of \(text.bounds)")
    }

    func testTextTypedAtTheStartOfATranscriptLineStaysInTheLineAndUndoGivesTheOldTextBack() async throws {
        let original = "The Ibex badge is ready."
        final class Edits { var texts: [UUID: String] = [:] }
        let speakers: [MeetingTranscriptLine.Speaker?] = [MeetingTranscriptLine.Speaker(track: .them, label: "Priya"), nil]
        for speaker in speakers {
            let name = speaker == nil ? "no speaker" : "a speaker"
            let id = UUID()
            let edits = Edits()
            let view = MeetingTranscriptView(
                lines: [
                    MeetingTranscriptLine(id: UUID(), time: "00:01", kind: .speech(speaker: speaker), text: "We start."),
                    MeetingTranscriptLine(id: id, time: "00:05", kind: .speech(speaker: speaker), text: original),
                ],
                hasSpeakers: speaker != nil,
                isEditable: true,
                edited: { texts, _ in edits.texts.merge(texts) { $1 } }
            )
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: view.frame(width: 480, height: 320))
            let shown = await waitUntil {
                window.contentView?.layoutSubtreeIfNeeded()
                return Self.textViews(in: window.contentView).first?.string.contains(original) == true
            }
            XCTAssertTrue(shown, name)
            let textView = try XCTUnwrap(Self.textViews(in: window.contentView).first, name)
            let start = (textView.string as NSString).range(of: original).location
            let none = NSRange(location: NSNotFound, length: 0)
            let steps: [(String, () -> Void, String)] = [
                ("typed at the start", {
                    textView.setSelectedRange(NSRange(location: start, length: 0))
                    textView.insertText("Now ", replacementRange: none)
                }, "Now " + original),
                ("deleted, then typed", {
                    textView.setSelectedRange(NSRange(location: start, length: original.utf16.count))
                    textView.deleteBackward(nil)
                    textView.insertText("Fresh", replacementRange: none)
                }, "Fresh"),
                ("composed with an input method", {
                    textView.setSelectedRange(NSRange(location: start, length: 0))
                    textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
                    textView.insertText("香", replacementRange: none)
                }, "香" + original),
                ("pasted at the start", {
                    let board = NSPasteboard(name: NSPasteboard.Name("SuniyeTests-\(UUID().uuidString)"))
                    defer { board.releaseGlobally() }
                    board.clearContents()
                    board.setString("Today ", forType: .string)
                    textView.setSelectedRange(NSRange(location: start, length: 0))
                    XCTAssertTrue(textView.readSelection(from: board, type: .string))
                }, "Today " + original),
            ]
            for (step, run, expected) in steps {
                textView.breakUndoCoalescing()
                run()
                XCTAssertEqual(edits.texts[id], expected, "\(name), \(step)")

                let undoManager = try XCTUnwrap(textView.undoManager, name)
                while undoManager.canUndo {
                    undoManager.undo()
                }
                XCTAssertEqual(edits.texts[id], original, "\(name), \(step), undone")
                XCTAssertEqual((textView.string as NSString).range(of: original).location, start, "\(name), \(step), undone")
            }
        }
    }

    func testTheTextOfATranscriptWithNoSpeakerStartsInTheSpeakerColumnOnEachRow() async throws {
        let text = "We start with the badge, then the release notes, then the plan for the next two weeks of the beta."
        let view = MeetingTranscriptView(
            lines: [MeetingTranscriptLine(id: UUID(), time: "00:01", kind: .speech(speaker: nil), text: text)],
            hasSpeakers: false,
            isEditable: true,
            edited: { _, _ in }
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: view.frame(width: 300, height: 320))
        let shown = await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            return Self.textViews(in: window.contentView).first?.string.contains(text) == true
        }
        XCTAssertTrue(shown)
        let textView = try XCTUnwrap(Self.textViews(in: window.contentView).first)
        let string = textView.string as NSString
        func rect(_ location: Int) -> NSRect {
            textView.firstRect(forCharacterRange: NSRange(location: location, length: 1), actualRange: nil)
        }
        let time = rect(string.range(of: "00:01").location)
        let first = rect(string.range(of: text).location)
        let secondRow = try XCTUnwrap((string.range(of: text).location ..< NSMaxRange(string.range(of: text))).first { rect($0).minY < first.minY - 1 })
        XCTAssertEqual(first.minX - time.minX, 64, accuracy: 1)
        XCTAssertEqual(rect(secondRow).minX, first.minX, accuracy: 1)
    }

    private static func menuItem(in menu: NSMenu?, key: String, modifiers: NSEvent.ModifierFlags) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.keyEquivalent == key, item.keyEquivalentModifierMask == modifiers {
                return item
            }
            if let found = menuItem(in: item.submenu, key: key, modifiers: modifiers) {
                return found
            }
        }
        return nil
    }

    private static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }

    /// The text cursor of `text`, nil while it has none.
    private static func cursor(of text: NSTextView) -> NSTextInsertionIndicator? {
        cursors(in: text).first
    }

    private static func cursors(in view: NSView) -> [NSTextInsertionIndicator] {
        view.subviews.flatMap { subview -> [NSTextInsertionIndicator] in
            if let cursor = subview as? NSTextInsertionIndicator { return [cursor] }
            return subview is NSTextView ? [] : cursors(in: subview)
        }
    }

    /// The texts whose cursor runs an animation, visible or not: each one makes
    /// the window draw again.
    private static func blinkingCursors(in texts: [NSTextView]) -> [NSTextView] {
        func animates(_ layer: CALayer?) -> Bool {
            guard let layer else { return false }
            return !(layer.animationKeys() ?? []).isEmpty || (layer.sublayers ?? []).contains { animates($0) }
        }
        return texts.filter { text in cursors(in: text).contains { animates($0.layer) } }
    }

    /// The text that a view draws, read with text recognition: in the test host
    /// SwiftUI text has no accessibility.
    private static func drawnText(of view: NSView?) throws -> String {
        guard let view,
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              )
        else { return "" }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let drawn = bitmap.cgImage,
              let context = CGContext(
                  data: nil, width: drawn.width, height: drawn.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return "" }
        let rect = CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height)
        context.setFillColor(.white)
        context.fill(rect)
        context.draw(drawn, in: rect)
        guard let image = context.makeImage() else { return "" }
        let request = VNRecognizeTextRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private static func textViews(in view: NSView?) -> [NSTextView] {
        guard let view else { return [] }
        return ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap { textViews(in: $0) }
    }

    /// "card action" for each call card that closed.
    private var cardAnswers: [String] {
        analytics.trackedEvents.filter { $0.name == "meeting_call_card" }.map { event in
            [event.props["kind"], event.props["action"]].map { value in
                if case let .label(text) = value {
                    return text
                }
                return "?"
            }.joined(separator: " ")
        }
    }

    /// The call apps that hold the microphone from now on, `seconds` later,
    /// as the read after a Core Audio listener sees them.
    private func hold(_ users: [MicrophoneUser], after seconds: TimeInterval = 0) {
        uptime += seconds
        microphone.anyInputRunning = !users.isEmpty
        microphone.users = users
        microphone.inputActivityChanged()
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async -> Bool {
        for _ in 0 ..< 500 {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }
}

// MARK: - Fakes

private extension Array where Element == Float {
    /// The samples `count` times in a row.
    func repeated(_ count: Int) -> [Float] {
        Array((0 ..< count).map { _ in self }.joined())
    }
}


private final class PushSource: MeetingAudioSource, @unchecked Sendable {
    @Locked var onSamples: (([Float]) -> Void)?
    @Locked var onEvent: ((MeetingAudioSourceEvent) -> Void)?
    @Locked private(set) var startCount = 0
    @Locked private(set) var stopCount = 0
    @Locked var failsToStart = false
    @Locked var whileStarting: () -> Void = {}
    @Locked private(set) var isStarting = false

    func start() throws {
        isStarting = true
        defer { isStarting = false }
        startCount += 1
        whileStarting()
        if failsToStart {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Inputs that `candidate` answers, by device ID.
    @Locked var candidates: [String: MeetingInputCandidate] = [:]
    /// A `candidate` read of this device waits for `answerCandidate()`.
    @Locked var holdsCandidate: String?
    @Locked private var heldCandidate: (() -> Void)?
    @Locked var answersSwitch: (String?) -> MeetingInputSwitch = { _ in .failed }
    /// The input choice of each switch, in order.
    @Locked private(set) var inputChoices: [String?] = []

    var candidateWaits: Bool {
        heldCandidate != nil
    }

    func stop() {
        stopCount += 1
    }

    func answerCandidate() {
        heldCandidate?()
        heldCandidate = nil
    }

    func push(_ samples: [Float]) {
        onSamples?(samples)
    }

    func candidate(_ deviceID: String, completion: @escaping @Sendable (MeetingInputCandidate?) -> Void) {
        let answer = candidates[deviceID]
        guard holdsCandidate == deviceID else {
            completion(answer)
            return
        }
        heldCandidate = { completion(answer) }
    }

    func useInput(_ choice: String?, completion: @escaping @Sendable (MeetingInputSwitch) -> Void) {
        inputChoices.append(choice)
        completion(answersSwitch(choice))
    }
}

@MainActor
private final class FakeHost: MeetingHost {
    private(set) var idleCount = 0

    var meetingInputDeviceID: String?
    /// The next access request waits for `answerAccess(_:)`.
    var holdsAccess = false
    private var accessRequest: CheckedContinuation<Bool, Never>?

    var waitsForAccess: Bool {
        accessRequest != nil
    }

    func requestMeetingMicrophoneAccess() async -> Bool {
        guard holdsAccess else { return true }
        holdsAccess = false
        return await withCheckedContinuation { accessRequest = $0 }
    }

    func answerAccess(_ granted: Bool) {
        accessRequest?.resume(returning: granted)
        accessRequest = nil
    }

    func meetingSummaryModelIsIdle() {
        idleCount += 1
    }

    func meetingSummaryAskedAgain() async {}

    private(set) var startErrors: [String] = []

    func meetingCouldNotStart(_ error: Error) {
        startErrors.append(error.localizedDescription)
    }

    private(set) var textEditingEnds = 0

    func endMeetingTextEditing() {
        textEditingEnds += 1
    }
}

/// Hears speech in audio that peaks at 0.25 or more.
private final class LoudSpeechDetector: SpeechDetecting {
    func containsSpeech(_ samples: [Float]) -> Bool {
        samples.contains { abs($0) >= 0.25 }
    }
}

/// Answers by the audio's peak level. While closed, a decode waits until it
/// opens or its task is canceled.
private actor WordEngine: TranscriptionServiceProtocol {
    private(set) var calls = 0
    private(set) var unloads = 0
    private(set) var warmUps = 0
    private(set) var waiting = false
    private(set) var canceled = 0
    private var isOpen = true
    private var unloadsWait = false
    private let words: [Float: String]

    init(words: [Float: String]) {
        self.words = words
    }

    func close() {
        isOpen = false
    }

    func open() {
        isOpen = true
    }

    func loadModel(config: RecognizerConfig) async throws {}

    /// An unload waits until `releaseUnloads`.
    func holdUnloads() {
        unloadsWait = true
    }

    func releaseUnloads() {
        unloadsWait = false
    }

    func unloadModel() async {
        while unloadsWait {
            try? await Task.sleep(for: .milliseconds(5))
        }
        unloads += 1
    }

    func warmUp() async {
        warmUps += 1
    }

    func transcribe(
        samples: [Float],
        sampleRate: Int,
        purpose: TranscriptionPurpose,
        onProgress: @escaping @Sendable (TranscriptionProgress) -> Void
    ) async throws -> String {
        calls += 1
        if !isOpen {
            waiting = true
            defer { waiting = false }
            while !isOpen {
                do {
                    try await Task.sleep(for: .milliseconds(5))
                } catch {
                    canceled += 1
                    throw error
                }
            }
        }
        let peak = samples.map(abs).max() ?? 0
        return words.first { abs($0.key - peak) < 0.02 }?.value ?? ""
    }
}

/// Answers each summary request by its kind; while closed, a request waits
/// until it opens or its task is canceled.
private actor GatedSummaryModel: MeetingSummaryModel {
    nonisolated let readsWholeTranscript: Bool
    nonisolated let addsToAnswers = false
    nonisolated var namesUser: Bool { !readsWholeTranscript }
    nonisolated let listsFactsByLine: Bool
    nonisolated let mixesUpMeetings: Bool
    nonisolated var learnsFromExamples: Bool { !mixesUpMeetings && !readsWholeTranscript }
    private(set) var kinds: [MeetingSummaryRequest.Kind] = []
    private(set) var inputs: [String] = []
    private(set) var waiting = false
    /// The most requests that ran at one time.
    private(set) var mostAtOnce = 0
    private var atOnce = 0
    private var isOpen = true
    private var held: MeetingSummaryRequest.Kind?
    private var failure: MeetingSummaryFailure?
    /// Of the requests for words that only help an Ask.
    private var wordsFailure: MeetingSummaryFailure?
    private var summaryAnswer = "Release plan\n## Overview\nShip on Friday."
    private var searchWords = "ship, Android, release, Thursday"
    /// No meeting holds it, so all meetings stay.
    private var topic = "gondola"
    private var wanted = "other"
    private var inEnglish = ""
    private var partItems: String?
    private var notesItems: String?
    /// The part whose reply the output limit cuts, and the reply before the cut.
    private var cut: (part: Int, reply: String)?
    /// One for each answer request, in order.
    private var answers: [Result<String, MeetingSummaryError>] = []
    private var overviewAnswer: Result<String, MeetingSummaryError> = .success("Title: Release plan\nThe team agreed to ship on Friday.")

    private let context: Int

    init(readsWholeTranscript: Bool = false, listsFactsByLine: Bool = false, mixesUpMeetings: Bool = false, contextTokens: Int = 4_096) {
        self.readsWholeTranscript = readsWholeTranscript
        self.listsFactsByLine = listsFactsByLine
        self.mixesUpMeetings = mixesUpMeetings
        context = contextTokens
    }

    func fail(with failure: MeetingSummaryFailure) {
        self.failure = failure
    }

    func answerSummary(with answer: String) {
        summaryAnswer = answer
    }

    func answerItems(part: String, notes: String) {
        partItems = part
        notesItems = notes
    }

    /// The reply to the items request of part `number` stops at the output
    /// limit after `reply`, as the local model's does.
    func cutPart(_ number: Int, after reply: String) {
        cut = (number, reply)
    }

    func answerQuestions(with answers: [String]) {
        self.answers = answers.map { .success($0) }
    }

    func answerQuestions(with answers: [Result<String, MeetingSummaryError>]) {
        self.answers = answers
    }

    func answerOverview(with answer: String) {
        overviewAnswer = .success(answer)
    }

    func failOverview(with failure: MeetingSummaryFailure) {
        overviewAnswer = .failure(.failed(failure))
    }

    func nameTopic(_ topic: String) {
        self.topic = topic
    }

    func nameWanted(_ wanted: String) {
        self.wanted = wanted
    }

    func translate(to english: String) {
        inEnglish = english
    }

    func failWords(with failure: MeetingSummaryFailure) {
        wordsFailure = failure
    }

    func succeed() {
        failure = nil
    }

    func close() {
        isOpen = false
    }

    /// Requests of `kind` wait until `open()`; the others run.
    func hold(_ kind: MeetingSummaryRequest.Kind) {
        held = kind
    }

    func open() {
        isOpen = true
        held = nil
    }

    func contextTokens() async -> Int {
        context
    }

    func tokenCount(_ text: String) async -> Int? {
        text.split(whereSeparator: \.isWhitespace).count
    }

    func generate(_ request: MeetingSummaryRequest) async throws -> String {
        kinds.append(request.kind)
        inputs.append(request.input)
        waiting = true
        atOnce += 1
        mostAtOnce = max(mostAtOnce, atOnce)
        defer {
            waiting = false
            atOnce -= 1
        }
        while !isOpen || request.kind == held {
            try await Task.sleep(for: .milliseconds(5))
        }
        if let failure {
            throw MeetingSummaryError.failed(failure)
        }
        if [.searchWords, .topic, .wanted].contains(request.kind), let wordsFailure {
            throw MeetingSummaryError.failed(wordsFailure)
        }
        switch request.kind {
        case .userNotes:
            if let notesItems {
                return notesItems
            }
            // The line about shipping is a decision.
            return request.input.contains("\nDone:") ? "Done: - we ship on friday; if QA passes" : "Decisions: - we ship on friday; if QA passes"
        case let .part(number, _):
            if let cut, cut.part == number {
                guard let complete = MeetingSummaryCutReply.complete(cut.reply, of: request) else { throw MeetingSummaryError.failed(.truncated) }
                throw MeetingSummaryCutReply(text: complete)
            }
            if let partItems {
                return partItems
            }
            return request.input.contains("\nDone:") ? "Done: Shipped the beta" : "Decisions: Ship on Friday"
        case .overview:
            return try overviewAnswer.get()
        case .summary, .join:
            return summaryAnswer
        case .searchWords:
            return searchWords
        case .topic:
            return topic
        case .wanted:
            return wanted
        case .inEnglish:
            return inEnglish
        case .answer, .recap:
            return answers.isEmpty ? "" : try answers.removeFirst().get()
        }
    }
}
