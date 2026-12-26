import Foundation

/// What the recorder hands on, in order, on its queue: 16 kHz samples of a
/// track that are in its file, and the position of the first one there.
struct MeetingRecorderOutput: Equatable, Sendable {
    let track: MeetingTrack
    let samples: [Float]
    let position: Int
}

enum MeetingRecorderEvent: Equatable, Sendable {
    case levels(you: Float, them: Float)
    /// The call track had no sound for `MeetingRecorder.callSilenceLimit`.
    /// `heardBefore` tells a call track that stopped from one that never
    /// delivered sound, which points at the permission. `since` is the
    /// recorded time of the last sound, or of the call track's start.
    case callAudioSilent(heardBefore: Bool, since: TimeInterval)
    case callAudioReturned
    case inputChanged(deviceName: String)
    /// The first audio of a track after its start, a pause, a restart or a
    /// failure.
    case trackStarted(MeetingTrack)
    /// Sent after the last audio before a pause.
    case paused
    /// Sent once, until the audio of the track comes back.
    case trackFailed(MeetingTrack, String)
    /// `outOfSpace` tells a full disk from any other write error.
    case storageFailed(String, outOfSpace: Bool)
}

/// Writes the two tracks of one meeting to disk, in step with the system
/// uptime clock.
///
/// - Paused time is not written; the meeting record keeps the pauses, and
///   `MeetingTimeline` maps audio positions back to the wall clock.
/// - A track that falls behind the clock by more than `gapThreshold` (a
///   device change, a slow start) gets silence, so a position in either file
///   means about the same moment. A track that runs ahead is not cut.
/// - While a dictation captures audio, the microphone track gets silence:
///   the dictated words are not meeting talk.
final class MeetingRecorder: @unchecked Sendable {
    static let callSilenceLimit: TimeInterval = 120
    /// Smaller gaps are timing jitter between blocks, not lost audio.
    static let gapThreshold: TimeInterval = 0.25
    /// The silence of a gap goes out in blocks of a minute at most, because a
    /// track can come back after an hour.
    private static let longestSilence = 60 * MeetingAudioFormat.sampleRate
    static let levelInterval: TimeInterval = 1.0 / 15

    var onOutput: ((MeetingRecorderOutput) -> Void)?
    var onEvent: ((MeetingRecorderEvent) -> Void)?

    /// Only audio makes a track `running`: a source can start and give none.
    private enum TrackState {
        case starting, running, failed
    }

    private let queue = DispatchQueue(label: "dev.suniye.meeting.recorder", qos: .userInitiated)
    private let keepers: [MeetingTrack: MeetingSourceKeeper]
    private let audioURL: (MeetingTrack) -> URL
    private let firstPosition: Int
    private let appends: Bool
    private let silenceCheckInterval = DispatchTimeInterval.seconds(1)
    private var writers: [MeetingTrack: MeetingAudioFileWriter] = [:]
    private var samplesWritten: [MeetingTrack: Int] = [:]
    private var lastLevel: [MeetingTrack: Float] = [:]
    private var lastLevelEmission: TimeInterval = 0
    private var startedAt: TimeInterval = 0
    private var pausedTotal: TimeInterval = 0
    private var pausedSince: TimeInterval?
    private var running = false
    private var microphoneMuted = false
    private var states: [MeetingTrack: TrackState] = [:]
    /// The last sound of the call track, or the first audio of its source.
    private var lastCallSound: TimeInterval = 0
    private var callTrackHeardSound = false
    private var reportedCallSilence = false
    private var silenceTimer: DispatchSourceTimer?

    /// A clock that does not jump: the time that a block arrives, the pause
    /// times and the silence of the call track.
    private let uptime: () -> TimeInterval

    /// `sources` without `.them` records the microphone only. The outputs
    /// count positions from `firstPosition`. With `appends`, the audio goes at
    /// the end of the files that are there, which hold the audio up to
    /// `firstPosition`.
    init(
        sources: [MeetingTrack: MeetingAudioSource],
        audioURL: @escaping (MeetingTrack) -> URL,
        firstPosition: Int = 0,
        appends: Bool = false,
        uptime: @escaping () -> TimeInterval
    ) {
        keepers = Dictionary(uniqueKeysWithValues: sources.map { ($0, MeetingSourceKeeper(source: $1, track: $0)) })
        self.uptime = uptime
        self.audioURL = audioURL
        self.firstPosition = firstPosition
        self.appends = appends
        for (track, keeper) in keepers {
            keeper.source.onSamples = { [weak self] samples in
                guard let self else { return }
                let arrival = self.uptime()
                queue.async { self.receive(samples, track: track, arrival: arrival) }
            }
            keeper.onEvent = { [weak self] event in
                self?.queue.async { self?.handle(event, track: track) }
            }
        }
    }

    var tracks: [MeetingTrack] {
        MeetingTrack.allCases.filter { keepers[$0] != nil }
    }

    /// The position after the last sample written to `track`.
    func position(of track: MeetingTrack) -> Int {
        queue.sync { samplesWritten[track] ?? firstPosition }
    }

    /// See `MeetingAudioSource.candidate(_:completion:)`.
    func youCandidate(_ deviceID: String) async -> MeetingInputCandidate? {
        guard let source = keepers[.you]?.source else { return nil }
        return await withCheckedContinuation { continuation in
            source.candidate(deviceID) { continuation.resume(returning: $0) }
        }
    }

    /// See `MeetingAudioSource.useInput(_:completion:)`.
    func useYouInput(_ choice: String?) async -> MeetingInputSwitch {
        guard let source = keepers[.you]?.source else { return .failed }
        return await withCheckedContinuation { continuation in
            source.useInput(choice) { continuation.resume(returning: $0) }
        }
    }

    /// A track that cannot start is reported as `trackFailed` and the other
    /// track records. Throws when no track starts. Waits for one track only:
    /// macOS can hold the first start of the call track until the user answers.
    func start() throws {
        try queue.sync {
            do {
                for track in tracks {
                    writers[track] = try appends ? MeetingAudioFileWriter(appendingTo: audioURL(track)) : MeetingAudioFileWriter(url: audioURL(track))
                    samplesWritten[track] = firstPosition
                    states[track] = .starting
                }
            } catch {
                closeWriters()
                throw error
            }
            startedAt = uptime()
            running = true
        }
        do {
            try startSources()
        } catch {
            queue.sync {
                running = false
                closeWriters()
            }
            throw error
        }
        queue.sync { startSilenceTimer() }
    }

    func stop() {
        stopSources()
        queue.sync {
            silenceTimer?.cancel()
            silenceTimer = nil
            running = false
            closeWriters()
        }
    }

    /// Stops both sources so the microphone indicator goes off while paused.
    /// The audio that a source hands over while it stops is still written.
    ///
    /// Returns the position of the pause in the files, or nil when nothing
    /// records. The tracks that record get silence up to it, so none of their
    /// audio after the pause starts before it.
    func pause() -> Int? {
        let isRecording: Bool = queue.sync { running && pausedSince == nil }
        guard isRecording else { return nil }
        stopSources()
        return queue.sync {
            let now = uptime()
            let end = samplesWritten.values.reduce(position(at: now), max)
            for track in tracks where states[track] == .running {
                writeSilence(to: track, until: end)
            }
            tracks.forEach(awaitAudio)
            pausedSince = now
            onEvent?(.paused)
            return end
        }
    }

    /// Throws when no track starts again: then the pause goes on, as if
    /// nobody had ended it.
    func resume() throws {
        let pause: (since: TimeInterval, earlier: TimeInterval)? = queue.sync {
            guard running, let since = pausedSince else { return nil }
            defer {
                pausedTotal += uptime() - since
                pausedSince = nil
            }
            return (since, pausedTotal)
        }
        guard let pause else { return }
        do {
            try startSources()
        } catch {
            queue.sync {
                pausedSince = pause.since
                pausedTotal = pause.earlier
            }
            throw error
        }
    }

    /// Builds the call track again from nothing: a broken tap can keep
    /// delivering silence until it is destroyed and created again.
    func restartCallAudio() {
        guard let keeper = keepers[.them] else { return }
        let isRecording: Bool = queue.sync { running && pausedSince == nil }
        guard isRecording else { return }
        AppLogger.shared.log(.info, "meeting recorder restarts the call track")
        keeper.stop()
        queue.sync { awaitAudio(of: .them) }
        keeper.startInBackground()
    }

    func setMicrophoneMuted(_ muted: Bool) {
        queue.async { self.microphoneMuted = muted }
    }

    /// Reports the call track's silence again, for a recording that starts
    /// to follow a call after it reported the silence once.
    func rearmCallSilence() {
        queue.async { self.reportedCallSilence = false }
    }

    // MARK: - Sources

    /// Waits for one track, the microphone first. The other one starts in the
    /// background, also when it failed here.
    private func startSources() throws {
        var firstFailure: Error?
        for track in tracks {
            do {
                try keepers[track]?.start()
                keepers.values.forEach { $0.startInBackground() }
                return
            } catch {
                AppLogger.shared.log(.error, "meeting recorder could not start track=\(track.rawValue) error=\(error.localizedDescription)")
                firstFailure = firstFailure ?? error
            }
        }
        if let firstFailure {
            throw firstFailure
        }
    }

    private func stopSources() {
        for track in tracks {
            keepers[track]?.stop()
        }
    }

    // MARK: - On `queue`

    /// `arrival` is when the source handed the block over, so time spent
    /// waiting on this queue does not count as a gap.
    private func receive(_ block: [Float], track: MeetingTrack, arrival: TimeInterval) {
        guard running, pausedSince == nil else { return }
        let samples = track == .you && microphoneMuted ? [Float](repeating: 0, count: block.count) : block
        let start = position(at: arrival) - samples.count
        let gap = start - (samplesWritten[track] ?? firstPosition)
        if Double(gap) > Self.gapThreshold * Double(MeetingAudioFormat.sampleRate) {
            writeSilence(to: track, until: start)
        }
        guard write(samples, to: track) else { return }
        if states[track] != .running {
            sourceGaveAudio(track, at: arrival)
        }

        let level = MeetingAudioFormat.rms(samples)
        if track == .them, level >= MeetingAudioFormat.silenceLevel {
            lastCallSound = arrival
            callTrackHeardSound = true
            if reportedCallSilence {
                reportedCallSilence = false
                onEvent?(.callAudioReturned)
            }
        }
        lastLevel[track] = AudioLevelMeter.level(rms: level)
        if arrival - lastLevelEmission >= Self.levelInterval {
            lastLevelEmission = arrival
            onEvent?(.levels(you: lastLevel[.you] ?? 0, them: lastLevel[.them] ?? 0))
        }
    }

    /// The position in the files that the clock has at `time`.
    private func position(at time: TimeInterval) -> Int {
        firstPosition + Int((time - startedAt - pausedTotal) * Double(MeetingAudioFormat.sampleRate))
    }

    private func writeSilence(to track: MeetingTrack, until end: Int) {
        for start in stride(from: samplesWritten[track] ?? firstPosition, to: end, by: Self.longestSilence) {
            guard write([Float](repeating: 0, count: min(Self.longestSilence, end - start)), to: track) else { return }
        }
    }

    /// Writes `samples` at the end of the track's file. False when the disk
    /// does not take them: the recording ends there.
    private func write(_ samples: [Float], to track: MeetingTrack) -> Bool {
        guard running, let writer = writers[track] else { return false }
        do {
            try writer.append(samples)
        } catch {
            AppLogger.shared.log(.error, "meeting recorder could not write track=\(track.rawValue) error=\(error.localizedDescription)")
            onEvent?(.storageFailed(error.localizedDescription, outOfSpace: MeetingAudioFileWriter.isOutOfSpace(error)))
            running = false
            return false
        }
        let position = samplesWritten[track] ?? firstPosition
        samplesWritten[track] = position + samples.count
        onOutput?(MeetingRecorderOutput(track: track, samples: samples, position: position))
        return true
    }

    private func handle(_ event: MeetingAudioSourceEvent, track: MeetingTrack) {
        switch event {
        case let .inputChanged(name):
            onEvent?(.inputChanged(deviceName: name))
        case let .failed(message):
            sourceFailed(track, message)
        }
    }

    private func awaitAudio(of track: MeetingTrack) {
        if states[track] == .running {
            states[track] = .starting
        }
    }

    private func sourceGaveAudio(_ track: MeetingTrack, at arrival: TimeInterval) {
        AppLogger.shared.log(.info, "meeting recorder track started track=\(track.rawValue)")
        states[track] = .running
        if track == .them {
            lastCallSound = arrival
            reportedCallSilence = false
        }
        onEvent?(.trackStarted(track))
    }

    private func sourceFailed(_ track: MeetingTrack, _ message: String) {
        guard states[track] != .failed else { return }
        AppLogger.shared.log(.error, "meeting recorder track failed track=\(track.rawValue) error=\(message)")
        states[track] = .failed
        lastLevel[track] = nil
        onEvent?(.trackFailed(track, message))
    }

    private func startSilenceTimer() {
        guard keepers[.them] != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + silenceCheckInterval, repeating: silenceCheckInterval)
        timer.setEventHandler { [weak self] in self?.checkCallSilence() }
        silenceTimer = timer
        timer.resume()
    }

    private func checkCallSilence() {
        guard running, states[.them] == .running, !reportedCallSilence else { return }
        if uptime() - lastCallSound >= Self.callSilenceLimit {
            reportedCallSilence = true
            onEvent?(.callAudioSilent(heardBefore: callTrackHeardSound, since: max(0, lastCallSound - startedAt - pausedTotal)))
        }
    }

    private func closeWriters() {
        for (track, writer) in writers {
            do {
                try writer.close()
            } catch {
                AppLogger.shared.log(.error, "meeting recorder could not close track=\(track.rawValue) error=\(error.localizedDescription)")
            }
        }
        writers = [:]
    }
}
