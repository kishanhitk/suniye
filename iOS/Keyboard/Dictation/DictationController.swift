import AVFAudio
import SuniyeTyping
import UIKit
import os

/// What the bar shows for dictation.
enum DictationState: Equatable {
    case ready
    case listening
    case transcribing
    /// The text went in, and Undo can take it out.
    case inserted(String)
    case message(DictationMessage)
}

enum DictationMessage: Equatable {
    case noFullAccess
    case noSpeech
    case microphoneDenied
    case interrupted
    case setupNeeded

    var text: String {
        switch self {
        case .noFullAccess: String(localized: "Allow Full Access to dictate")
        case .noSpeech: String(localized: "No speech detected. Try a short phrase.")
        case .microphoneDenied: String(localized: "Microphone access was denied.")
        case .interrupted: String(localized: "Audio capture was interrupted. Try again.")
        case .setupNeeded: String(localized: "Open Suniye to set up dictation.")
        }
    }

    var detail: String? {
        self == .noFullAccess ? String(localized: "Settings › Apps › Suniye › Keyboards") : nil
    }

    var isWarning: Bool { self != .noFullAccess }
}

/// One dictation at a time: the Suniye key starts it on touch-down, a hold of 300 ms or more stops
/// it on release, and a shorter tap leaves it listening until the check mark. The text goes in at
/// the cursor, and Undo takes it out again. Apple Speech gives the live words. Nano gives the text
/// of a dictation that it can take when it is ready at the stop, and Apple Speech otherwise.
final class DictationController {
    var onChange: ((DictationState) -> Void)?
    /// After the controller has changed the text, so that the typing engine reads it again.
    var onEdit: (() -> Void)?
    /// The preview of a busy dictation. Each dictation starts with an empty one.
    var onPreview: ((DictationPreview) -> Void)?
    private(set) var state: DictationState = .ready {
        didSet {
            if state != oldValue { onChange?(state) }
        }
    }

    /// A dictation listens or its text is on its way.
    var isBusy: Bool { state == .listening || state == .transcribing }
    let voice = DotScopeVoice()

    private static let holdToStop: Duration = .milliseconds(300)
    /// The capture runs on after the stop, so that the last word is not cut.
    private static let captureTail: Duration = .milliseconds(200)
    /// The preview covers the keys until the text comes, so a speech model that never answers
    /// must not keep it there.
    private static let transcriptionLimit: Duration = .seconds(15)
    private nonisolated static let log = Logger(subsystem: "dev.suniye.ios.keyboard", category: "dictation")

    private let target: TextTarget
    private unowned let host: UIView
    private lazy var microphone = makeMicrophone()
    private let tap: UIImpactFeedbackGenerator
    private let alert: UINotificationFeedbackGenerator
    private var dictation = 0
    private var pressedAt: ContinuousClock.Instant?
    /// Starts the speech session of the current dictation and gives it the samples that came first.
    private var speechStart: Task<AppleSpeechSession?, Never>?
    /// Set when `speechStart` has given the session its first samples.
    private var speech: AppleSpeechSession?
    private var sampleRate: Double?
    /// Samples that came before the speech session was ready.
    private var pending: [Data] = []
    private let nano: NanoEngine?
    private var transcription: Transcription?

    init(target: TextTarget, view: UIView, nano: NanoEngine?) {
        self.target = target
        self.nano = nano
        host = view
        tap = UIImpactFeedbackGenerator(style: .light, view: view)
        alert = UINotificationFeedbackGenerator(view: view)
    }

    /// Loads the recorder's web page, so that the first dictation does not wait for it.
    func prepare() {
        _ = microphone
    }

    /// Touch-down on the Suniye key, or on the check mark in its place.
    func keyDown(hasFullAccess: Bool) {
        switch state {
        case .transcribing:
            return
        case .listening:
            stop()
        case .ready, .inserted, .message:
            guard hasFullAccess else {
                show(.noFullAccess)
                return
            }
            start()
        }
    }

    func keyUp() {
        guard state == .listening, let pressedAt else { return }
        self.pressedAt = nil
        if ContinuousClock.now - pressedAt >= Self.holdToStop {
            stop()
        }
    }

    /// A tap on the preview: the dictation stops as with the check mark. Returns false when it
    /// no longer listens.
    func finish() -> Bool {
        guard state == .listening else { return false }
        stop()
        return true
    }

    func cancel() {
        guard isBusy else { return }
        end()
        state = .ready
    }

    func undo() {
        guard case .inserted(let text) = state else { return }
        if canUndo(text) {
            for _ in text { target.deleteBackward() }
            onEdit?()
        }
        state = .ready
    }

    /// Another key: a message or the Undo offer goes away.
    func keyPressed() {
        switch state {
        case .inserted, .message: state = .ready
        case .ready, .listening, .transcribing: break
        }
    }

    /// The user or the host app changed the text or the selection. Undo stays only while it can
    /// still work.
    func textDidChange() {
        if case .inserted(let text) = state, !canUndo(text) {
            state = .ready
        }
    }

    func memoryWarning() {
        transcription?.memoryWarning()
    }

    /// The keyboard is going away, or its dictation controls are.
    func reset() {
        if isBusy {
            end()
        }
        state = .ready
    }

    private func start() {
        dictation += 1
        let current = dictation
        pressedAt = .now
        speech = nil
        pending = []
        sampleRate = nil
        transcription = Transcription(nano: nano)
        voice.loudness = AudioLevelMeter.silentLoudness
        onPreview?(DictationPreview())
        state = .listening
        tap.impactOccurred()
        announce(String(localized: "Listening"))
        microphone.start()
        let publishPreview: (DictationPreview) -> Void = { [weak self] preview in self?.publish(preview, of: current) }
        speechStart = Task {
            let session: AppleSpeechSession
            do {
                session = try await AppleSpeechSession.start(onPreview: publishPreview)
            } catch {
                Self.log.error("Apple Speech did not start: \(error, privacy: .public)")
                if current == dictation {
                    end()
                    fail(.setupNeeded)
                }
                return nil
            }
            guard current == dictation else { return session }
            if let sampleRate {
                for samples in pending { session.append(samples, sampleRate: sampleRate) }
            }
            pending = []
            speech = session
            return session
        }
    }

    /// The microphone stops after the tail, and the text comes when its last samples are in.
    private func stop() {
        pressedAt = nil
        state = .transcribing
        tap.impactOccurred()
        announce(String(localized: "Transcribing"))
        let current = dictation
        Task {
            try? await Task.sleep(for: Self.captureTail)
            guard current == dictation else { return }
            microphone.stop()
        }
        Task {
            try? await Task.sleep(for: Self.captureTail + Self.transcriptionLimit)
            guard current == dictation, state == .transcribing else { return }
            if let fallback = transcription?.fallback, !fallback.isEmpty {
                Self.log.error("Nano gave no text in time")
                complete(with: fallback)
            } else {
                Self.log.error("No text in time")
                end()
                fail(.interrupted)
            }
        }
    }

    private func transcribe(_ current: Int) async {
        // Without a session, the task in start() reports the failure.
        guard let session = await speechStart?.value, let transcription, current == dictation, state == .transcribing else { return }
        let text = await transcription.text(from: session)
        guard current == dictation, state == .transcribing else { return }
        if let text {
            complete(with: text)
        } else {
            dropSpeech()
            fail(.interrupted)
        }
    }

    /// The text goes in, or the message says that there was no speech.
    private func complete(with text: String) {
        dropSpeech()
        if text.isEmpty {
            fail(.noSpeech)
        } else {
            insert(text)
        }
    }

    private func insert(_ transcript: String) {
        let text = DictationText.insertion(transcript, after: target.textBeforeCursor)
        target.insert(text)
        onEdit?()
        state = .inserted(text)
        announce(transcript)
    }

    private func publish(_ preview: DictationPreview, of current: Int) {
        guard current == dictation, isBusy else { return }
        onPreview?(preview)
    }

    private func canUndo(_ text: String) -> Bool {
        !target.hasSelection && DictationText.canRemove(text, before: target.textBeforeCursor)
    }

    private func handle(_ event: WebMicrophone.Event) {
        switch event {
        case .started(let rate):
            sampleRate = rate
            transcription?.begin(sampleRate: rate)
        case .samples(let samples):
            guard isBusy, let sampleRate else { return }
            if state == .listening {
                voice.loudness = Self.loudness(samples)
            }
            transcription?.append(samples)
            if let speech {
                speech.append(samples, sampleRate: sampleRate)
            } else {
                pending.append(samples)
            }
        case .failed(let failure):
            guard isBusy else { return }
            end()
            if failure == .denied {
                fail(.microphoneDenied)
            } else {
                Task { await Self.letOtherAudioResume() }
                fail(.interrupted)
            }
        case .stopped:
            Task { await Self.letOtherAudioResume() }
            if state == .transcribing {
                let current = dictation
                Task { await transcribe(current) }
            }
        }
    }

    /// Stops the microphone and drops the speech session.
    private func end() {
        dictation += 1
        pressedAt = nil
        microphone.stop()
        voice.loudness = AudioLevelMeter.silentLoudness
        let starting = speechStart
        dropSpeech()
        pending = []
        Task { await starting?.value?.cancel() }
    }

    /// Drops the speech session and the transcription.
    private func dropSpeech() {
        speech = nil
        speechStart = nil
        transcription?.cancel()
        transcription = nil
    }

    private func fail(_ message: DictationMessage) {
        alert.notificationOccurred(.warning)
        show(message)
    }

    private func show(_ message: DictationMessage) {
        state = .message(message)
        announce(message.text)
    }

    private func announce(_ text: String) {
        let announcement = NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true])
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }

    /// Players that the recording stopped resume only when an app ends its own audio session
    /// with that notice. The calls can block, so they run off the main actor.
    @concurrent private nonisolated static func letOtherAudioResume() async {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(true)
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            log.error("The audio session did not let other audio resume: \(error, privacy: .public)")
        }
    }

    private func makeMicrophone() -> WebMicrophone {
        let microphone = WebMicrophone(host: host)
        microphone.onEvent = { [weak self] event in self?.handle(event) }
        return microphone
    }

    private static func loudness(_ samples: Data) -> Float {
        samples.withUnsafeBytes { bytes in
            let values = bytes.bindMemory(to: Int16.self)
            guard !values.isEmpty else { return AudioLevelMeter.silentLoudness }
            var sum: Float = 0
            for value in values {
                let sample = Float(value) / 32768
                sum += sample * sample
            }
            return AudioLevelMeter.loudness(rms: (sum / Float(values.count)).squareRoot())
        }
    }
}
