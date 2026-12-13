import AVFAudio
import Observation
import UIKit
import os

/// A dictation in the app: the microphone, Apple Speech's live words, and the text from Nano or
/// Apple Speech, after Magic Format when it is on. Each dictation goes to Transcripts.
@Observable
final class AppDictation {
    enum State: Equatable {
        case ready
        case starting
        case listening(since: Date)
        case transcribing
        case formatting
        case done(Transcript)
        case failed(Failure)
    }

    enum Failure: Equatable {
        case microphoneDenied
        /// The phone has no English model for Apple Speech yet.
        case speechMissing
        /// Apple Speech has no English model for this phone.
        case speechUnsupported
        case noSpeech
        /// The microphone or the speech model stopped.
        case interrupted
    }

    private(set) var state = State.ready {
        didSet {
            guard state != oldValue else { return }
            onChange?(state)
            if let announcement {
                VoiceOver.announce(announcement)
            }
        }
    }
    private(set) var preview = DictationPreview()
    @ObservationIgnored let voice = DotScopeVoice()
    /// Also while the app is in the background, where its views do not update.
    @ObservationIgnored var onChange: ((State) -> Void)?

    private static let log = Logger(subsystem: "dev.suniye.ios", category: "dictation")
    /// A dictation stops by itself after it listened this long, as on the Mac.
    private static let listeningLimit: Duration = .seconds(10 * 60)

    private let library: TranscriptLibrary
    private let speech: SpeechAssets
    private let nano: AppNano?
    private let microphone = AppMicrophone()
    private var recording: AppMicrophone.Recording?
    private var transcription: Transcription?
    private var feed: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    /// Counts dictations, so that the work of one that ended does nothing.
    private var dictation = 0

    init(library: TranscriptLibrary, speech: SpeechAssets, nano: AppNano?) {
        self.library = library
        self.speech = speech
        self.nano = nano
    }

    var isBusy: Bool {
        switch state {
        case .starting, .listening, .transcribing, .formatting: true
        case .ready, .done, .failed: false
        }
    }

    /// The line for the step of a busy dictation.
    var status: LocalizedStringResource {
        switch state {
        case .transcribing: "Transcribing…"
        case .formatting: "Formatting…"
        case .ready, .starting, .listening, .done, .failed: "Listening…"
        }
    }

    /// What the dictation field shows while the dictation is busy.
    var stage: DotScopeStage {
        switch state {
        case .transcribing: .working
        case .formatting: .formatting
        case .ready, .starting, .listening, .done, .failed: .listening
        }
    }

    /// The microphone starts first, and Apple Speech catches up with its samples.
    func start() async {
        guard !isBusy else { return }
        dictation += 1
        let current = dictation
        preview = DictationPreview()
        voice.loudness = AudioLevelMeter.silentLoudness
        state = .starting
        nano?.load()
        let allowed = await Self.allowMicrophone()
        guard current == dictation else { return }
        guard allowed else {
            state = .failed(.microphoneDenied)
            return
        }
        let recording: AppMicrophone.Recording
        do {
            recording = try await microphone.start()
        } catch {
            Self.log.error("The microphone did not start: \(error, privacy: .public)")
            if current == dictation {
                state = .failed(.interrupted)
            }
            return
        }
        guard current == dictation else {
            await microphone.stop(recording)
            return
        }
        self.recording = recording
        let transcription = Transcription(nano: nano) { [weak self] preview in
            guard let self, current == dictation, isBusy else { return }
            self.preview = preview
        } onFailure: { [weak self] in
            guard let self, current == dictation else { return }
            end()
            state = .failed(speechFailure)
            if speech.status == .failed {
                Task { await speech.install() }
            }
        }
        transcription.begin(sampleRate: recording.sampleRate)
        self.transcription = transcription
        state = .listening(since: .now)
        limit = Task { [weak self] in
            do { try await Task.sleep(for: Self.listeningLimit) } catch { return }
            guard let self, current == dictation else { return }
            Task { await self.stop() }
        }
        feed = Task { [weak self] in
            for await event in recording.events {
                guard let self else { return }
                switch event {
                case .piece(let piece):
                    transcription.append(piece.samples)
                    if case .listening = state {
                        voice.loudness = AudioLevelMeter.loudness(rms: piece.rms)
                    }
                case .interrupted:
                    Self.log.notice("The microphone was interrupted")
                    Task { await self.stop() }
                }
            }
        }
    }

    /// The text comes after the tail of audio is in. Transcripts gets the dictated text before
    /// Magic Format runs, so that the text stays when iOS ends the app meanwhile.
    func stop() async {
        guard case .listening = state else { return }
        limit?.cancel()
        limit = nil
        // In the background, the microphone kept the app running until now.
        let work = BackgroundWork(name: "Transcription")
        defer { work.end() }
        let current = dictation
        state = .transcribing
        voice.loudness = AudioLevelMeter.silentLoudness
        try? await Task.sleep(for: Transcription.captureTail)
        guard current == dictation, let recording else { return }
        self.recording = nil
        await microphone.stop(recording)
        await feed?.value
        guard current == dictation, let transcription else { return }
        let text = await transcription.text()
        // When Apple Speech did not start, its failure has ended the dictation.
        guard current == dictation else { return }
        self.transcription = nil
        feed = nil
        guard let text else {
            state = .failed(.interrupted)
            return
        }
        guard !text.isEmpty else {
            state = .failed(.noSpeech)
            return
        }
        let transcript = Transcript(text: text)
        await library.save(transcript)
        guard current == dictation else { return }
        guard MagicFormat.isOn else {
            state = .done(transcript)
            return
        }
        state = .formatting
        let formatted = transcript.formatted(await MagicFormat.format(text))
        guard current == dictation else { return }
        if formatted != transcript {
            await library.save(formatted)
            guard current == dictation else { return }
        }
        state = .done(formatted)
    }

    /// Ends the dictation and drops its audio.
    func cancel() {
        end()
        state = .ready
    }

    /// Ends a dictation that still listens. One that makes its text goes on.
    func cancelListening() {
        switch state {
        case .starting, .listening: cancel()
        case .ready, .transcribing, .formatting, .done, .failed: break
        }
    }

    /// Asks for the microphone the first time. The keyboard records only when the app has it.
    @discardableResult
    static func allowMicrophone() async -> Bool {
        if AVAudioApplication.shared.recordPermission == .undetermined {
            await AVAudioApplication.requestRecordPermission()
        }
        return AVAudioApplication.shared.recordPermission == .granted
    }

    /// What VoiceOver says when the dictation gets to its state.
    private var announcement: String? {
        switch state {
        case .listening: String(localized: "Listening")
        case .transcribing: String(localized: "Transcribing")
        case .formatting: String(localized: "Formatting")
        case .done(let transcript): transcript.text
        case .failed(let failure): String(localized: failure.message)
        case .ready, .starting: nil
        }
    }

    /// Why Apple Speech did not start.
    private var speechFailure: Failure {
        switch speech.status {
        case .checking, .failed: .speechMissing
        case .unsupported: .speechUnsupported
        case .ready: .interrupted
        }
    }

    /// Stops the microphone and the speech models. The work of the dictation that ran does nothing
    /// after this.
    private func end() {
        dictation += 1
        if let recording {
            self.recording = nil
            Task { [microphone] in await microphone.stop(recording) }
        }
        feed?.cancel()
        feed = nil
        limit?.cancel()
        limit = nil
        transcription?.cancel()
        transcription = nil
        voice.loudness = AudioLevelMeter.silentLoudness
    }
}

extension AppDictation.Failure {
    var message: LocalizedStringResource {
        switch self {
        case .microphoneDenied: "Microphone access was denied."
        case .speechMissing: "The speech model is still downloading. Try again in a minute."
        case .speechUnsupported: "This iPhone has no English speech model for dictation."
        case .noSpeech: "No speech heard. Try again."
        case .interrupted: "The dictation stopped. Try again."
        }
    }
}

/// Time in the background to finish a task. iOS ends the time when it runs out.
private final class BackgroundWork {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
