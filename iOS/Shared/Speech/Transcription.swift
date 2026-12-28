import Foundation
import SuniyeAnalytics
import os

/// The speech models of one dictation. The microphone starts first, and its samples wait until
/// Apple Speech is ready, so that the first words are not lost. Apple Speech gives the live words.
/// Nano gives the text when Nano is ready at the stop and has all of the audio, and Apple Speech
/// gives it otherwise.
final class Transcription {
    /// What the speech models heard.
    enum Heard {
        case nano(String)
        /// Apple Speech wrote the text, because Nano could not.
        case apple(String, because: ASRFallback)
        /// No words.
        case nothing

        var text: String? {
            switch self {
            case .nano(let text), .apple(let text, _): text
            case .nothing: nil
            }
        }

        /// Nil when Nano wrote the text, or when there are no words.
        var appleReason: ASRFallback? {
            if case .apple(_, let reason) = self { reason } else { nil }
        }
    }

    /// The microphone records a little after the stop, so that the last word is whole.
    static let captureTail: Duration = .milliseconds(200)
    private static let log = Logger(category: "dictation")

    private let nano: (any NanoDecoding)?
    /// Starts Apple Speech and gives it the samples that came first. Nil when it did not start.
    private var speechStart: Task<AppleSpeechSession?, Never>?
    /// Set when Apple Speech has the samples that came before it was ready.
    private var speech: AppleSpeechSession?
    private var sampleRate: Double?
    /// Samples that came before Apple Speech was ready.
    private var pending: [Data] = []
    /// The audio for Nano, while Nano can be ready at the stop.
    private var audio: KeptSamples?
    /// Why there is no audio for Nano.
    private var noAudio = ASRFallback.noAudio
    /// Apple Speech's fast text on the Nano path: nil until its analyzer has finished, and when it
    /// failed.
    private(set) var fallback: String?
    private var decode: Task<String?, any Error>?
    private var hearing: Task<Heard?, Never>?
    /// A memory warning took Nano away from this dictation.
    private var memoryWarned = false
    private var isCancelled = false

    /// Starts Apple Speech. `onFailure` runs when it does not start, unless the dictation was
    /// cancelled first.
    init(nano: (any NanoDecoding)?, onPreview: @escaping (DictationPreview) -> Void, onFailure: @escaping () -> Void) {
        self.nano = nano
        speechStart = Task { await startSpeech(onPreview: onPreview, onFailure: onFailure) }
    }

    /// The microphone started at `sampleRate`.
    func begin(sampleRate: Double) {
        self.sampleRate = sampleRate
        guard nano?.wantsSamples == true else { return }
        do {
            audio = try KeptSamples(sampleRate: sampleRate)
        } catch {
            Self.log.error("No resampler for Nano: \(error, privacy: .public)")
        }
    }

    /// Mono 16-bit samples from the microphone, after `begin`.
    func append(_ samples: Data) {
        guard let sampleRate else { return }
        if let speech {
            speech.append(samples, sampleRate: sampleRate)
        } else {
            pending.append(samples)
        }
        guard audio != nil else { return }
        do {
            try audio?.append(samples)
        } catch {
            Self.log.error("Nano's audio was not resampled: \(error, privacy: .public)")
            dropAudio(.noAudio)
            return
        }
        if audio?.fitsNano == false {
            dropAudio(.tooLong)
        }
    }

    /// The keyboard is short of memory: a decode ends at its next step, so that Nano can let go of
    /// its memory, and Apple Speech gives the text.
    func memoryWarning() {
        if nano?.wantsSamples == true {
            memoryWarned = true
        }
        decode?.cancel()
    }

    /// The dictation ended before its text came: the audio goes, and Apple Speech stops.
    func cancel() {
        isCancelled = true
        pending = []
        audio = nil
        decode?.cancel()
        let speechStart = speechStart
        Task { await speechStart?.value?.cancel() }
    }

    /// What the speech models heard in all of the microphone's samples, or nil when Apple Speech
    /// did not start or the speech models failed. The speech models run once, and each call gets
    /// their answer.
    func text() async -> Heard? {
        if let hearing {
            return await hearing.value
        }
        let hearing = Task { await hear() }
        self.hearing = hearing
        return await hearing.value
    }

    /// On the Nano path, Apple Speech's fast analyzer finishes first. Its text is the fallback, and
    /// a dictation in which it heard no words is not decoded: Cohere writes text for some room
    /// noise. Free memory can change while the fast analyzer finishes, so Nano admits the decode
    /// again.
    private func hear() async -> Heard? {
        guard let session = await speechStart?.value, !isCancelled else { return nil }
        if let reason = appleReason() {
            do {
                return Self.apple(try await session.finish(fast: false), because: reason)
            } catch {
                Self.log.error("Apple Speech failed: \(error, privacy: .public)")
                return nil
            }
        }
        let started = ContinuousClock.now
        do {
            fallback = try await session.finish(fast: true)
        } catch {
            Self.log.error("Apple Speech failed: \(error, privacy: .public)")
        }
        if fallback?.isEmpty == true {
            return .nothing
        }
        guard !isCancelled, let nano, let samples = audio?.samples else {
            return fallback.map { Self.apple($0, because: noAudio) }
        }
        audio = nil
        if let refusal = nano.admitDecode() {
            Self.log.notice("Fast text: \(refusal.description, privacy: .public)")
            return fallback.map { Self.apple($0, because: reason(refusal)) }
        }
        let decode = Task { try await nano.transcribe(samples) }
        self.decode = decode
        let text = try? await decode.value
        Self.log.notice("Nano path in \(ContinuousClock.now - started, privacy: .public): \(text?.isEmpty == false ? "Nano text" : "no Nano text", privacy: .public)")
        if let text, !text.isEmpty {
            return .nano(text)
        }
        return fallback.map { Self.apple($0, because: memoryWarned ? .memory : .noText) }
    }

    private func startSpeech(onPreview: @escaping (DictationPreview) -> Void, onFailure: () -> Void) async -> AppleSpeechSession? {
        let session: AppleSpeechSession
        do {
            session = try await AppleSpeechSession.start(onPreview: onPreview)
        } catch {
            Self.log.error("Apple Speech did not start: \(error, privacy: .public)")
            if !isCancelled {
                onFailure()
            }
            return nil
        }
        guard !isCancelled else { return session }
        if let sampleRate {
            for samples in pending {
                session.append(samples, sampleRate: sampleRate)
            }
        }
        pending = []
        speech = session
        return session
    }

    /// The keyboard unloads Nano at a memory warning, and Nano then refuses as if it never loaded.
    private func reason(_ refusal: NanoRefusal) -> ASRFallback {
        if memoryWarned, case .absent = refusal { return .memory }
        return ASRFallback(refusal)
    }

    /// Nil when Nano takes the dictation.
    private func appleReason() -> ASRFallback? {
        guard let nano else {
            Self.log.notice("Apple Speech text: no model store")
            return .noModel
        }
        if let refusal = nano.admitDecode() {
            Self.log.notice("Apple Speech text: \(refusal.description, privacy: .public)")
            return reason(refusal)
        }
        guard audio == nil else { return nil }
        Self.log.notice("Apple Speech text: \(self.noAudio.rawValue, privacy: .public)")
        return noAudio
    }

    private static func apple(_ text: String, because reason: ASRFallback) -> Heard {
        text.isEmpty ? .nothing : .apple(text, because: reason)
    }

    private func dropAudio(_ reason: ASRFallback) {
        guard audio != nil else { return }
        audio = nil
        noAudio = reason
    }
}
