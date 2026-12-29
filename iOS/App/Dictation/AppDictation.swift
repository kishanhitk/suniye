import AVFAudio
import Observation
import SuniyeAnalytics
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

    enum Origin {
        /// The first dictation in setup.
        case setup
        /// The recorder that the keyboard opens.
        case keyboard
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

    private static let log = Logger(category: "dictation")
    /// A dictation stops by itself after it listened this long, as on the Mac.
    private static let listeningLimit: Duration = .seconds(10 * 60)

    private let library: TranscriptLibrary
    private let speech: SpeechAssets
    private let nano: AppNano?
    private let analytics: any Analytics
    private var record: DictationRecord?
    private let microphone = AppMicrophone()
    private var recording: AppMicrophone.Recording?
    private var transcription: Transcription?
    private var feed: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    /// Counts dictations, so that the work of one that ended does nothing.
    private var dictation = 0

    init(library: TranscriptLibrary, speech: SpeechAssets, nano: AppNano?, analytics: any Analytics) {
        self.library = library
        self.speech = speech
        self.nano = nano
        self.analytics = analytics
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
    func start(for origin: Origin) async {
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
            analytics.track(.dictationBlocked(reason: .micDenied))
            return
        }
        let recording: AppMicrophone.Recording
        do {
            recording = try await microphone.start()
        } catch {
            Self.log.error("The microphone did not start: \(error, privacy: .public)")
            if current == dictation {
                state = .failed(.interrupted)
                analytics.track(.audioCaptureFailed(outcome: .unknown))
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
            let failure = speechFailure
            state = .failed(failure)
            analytics.track(.error(type: .transcription, code: failure == .interrupted ? .unknown : .notFound))
            if speech.status == .failed {
                Task { await speech.install() }
            }
        }
        transcription.begin(sampleRate: recording.sampleRate)
        self.transcription = transcription
        record = switch origin {
        case .setup: DictationRecord(source: .app, destination: .onboardingPractice, insertion: .notInserted)
        case .keyboard: DictationRecord(source: .openApp, destination: .keyboard, insertion: .notInserted)
        }
        state = .listening(since: .now)
        limit = Task { [weak self] in
            do { try await Task.sleep(for: Self.listeningLimit) } catch { return }
            guard let self, current == dictation else { return }
            Task { await self.stop() }
        }
        feed = Task { [weak self] in
            var interrupted = false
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
                    // An interruption and an engine change can come together, and during the tail
                    // after stop().
                    guard !interrupted, case .listening = state else { continue }
                    interrupted = true
                    analytics.track(.audioCaptureInterrupted(reason: .unknown))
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
        record?.stop()
        state = .transcribing
        voice.loudness = AudioLevelMeter.silentLoudness
        try? await Task.sleep(for: Transcription.captureTail)
        guard current == dictation, let recording else { return }
        self.recording = nil
        await microphone.stop(recording)
        await feed?.value
        guard current == dictation, let transcription else { return }
        record?.startTranscribing()
        let heard = await transcription.text()
        // When Apple Speech did not start, its failure has ended the dictation.
        guard current == dictation else { return }
        self.transcription = nil
        feed = nil
        guard let heard else {
            record = nil
            state = .failed(.interrupted)
            analytics.track(.error(type: .transcription, code: .unknown))
            return
        }
        guard let text = heard.text else {
            record = nil
            state = .failed(.noSpeech)
            analytics.track(.dictationEmpty(reason: .noSpeech))
            return
        }
        record?.transcribed(appleReason: heard.appleReason)
        let transcript = Transcript(text: text)
        await library.save(transcript)
        guard current == dictation else { return }
        guard MagicFormat.isOn else {
            complete(transcript)
            return
        }
        state = .formatting
        record?.startFormatting()
        let outcome = await MagicFormat.format(text)
        guard current == dictation else { return }
        record?.formatted(fallback: outcome.fallback)
        let formatted = transcript.formatted(outcome.text)
        let isSaved = await library.replace(formatted)
        guard current == dictation else { return }
        guard isSaved else {
            record = nil
            state = .ready
            return
        }
        complete(formatted)
    }

    /// Ends the dictation and drops its audio.
    func cancel() {
        let stage: DictationCancelStage? = switch state {
        case .starting, .listening: .recording
        case .transcribing: .transcribing
        case .formatting: .formatting
        case .ready, .done, .failed: nil
        }
        if let stage {
            analytics.track(.dictationCancelled(stage: stage))
        }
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

    private func complete(_ transcript: Transcript) {
        if let record {
            analytics.track(record.completed(transcript.text))
        }
        record = nil
        state = .done(transcript)
    }

    /// Stops the microphone and the speech models. The work of the dictation that ran does nothing
    /// after this.
    private func end() {
        dictation += 1
        record = nil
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
