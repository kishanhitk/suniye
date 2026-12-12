import Foundation
import os

/// The text of one dictation. Nano gives it when Nano is ready at the stop and has all of the
/// audio, and Apple Speech gives it otherwise.
final class Transcription {
    private static let log = Logger(subsystem: "dev.suniye.ios.keyboard", category: "dictation")

    private let nano: NanoEngine?
    /// The audio for Nano, while Nano can be ready at the stop.
    private var audio: KeptSamples?
    /// Why there is no audio for Nano.
    private var noAudio = "no samples"
    /// Apple Speech's fast text on the Nano path: nil until its analyzer has finished, and when it
    /// failed.
    private(set) var fallback: String?
    private var decode: Task<String?, any Error>?
    private var isCancelled = false

    init(nano: NanoEngine?) {
        self.nano = nano
    }

    /// The microphone started at `sampleRate`.
    func begin(sampleRate: Double) {
        guard nano?.wantsSamples == true else { return }
        do {
            audio = try KeptSamples(sampleRate: sampleRate)
        } catch {
            Self.log.error("No resampler for Nano: \(error, privacy: .public)")
            noAudio = "no resampler"
        }
    }

    func append(_ samples: Data) {
        guard audio != nil else { return }
        do {
            try audio?.append(samples)
        } catch {
            Self.log.error("Nano's audio was not resampled: \(error, privacy: .public)")
            dropAudio("resampling failed")
            return
        }
        if audio?.fitsNano == false {
            dropAudio("longer than Nano takes")
        }
    }

    /// The keyboard is short of memory: a decode ends at its next step, so that Nano can let go of
    /// its memory, and Apple Speech gives the text.
    func memoryWarning() {
        decode?.cancel()
    }

    /// The dictation ended before its text came.
    func cancel() {
        isCancelled = true
        audio = nil
        decode?.cancel()
    }

    /// The text, or nil when the speech models failed. On the Nano path, Apple Speech's fast
    /// analyzer finishes first. Its text is the fallback, and a dictation in which it heard no
    /// words is not decoded: Cohere writes text for some room noise. Free memory can change while
    /// the fast analyzer finishes, so Nano admits the decode again.
    func text(from session: AppleSpeechSession) async -> String? {
        if let reason = appleReason() {
            Self.log.notice("Apple Speech text: \(reason, privacy: .public)")
            do {
                return try await session.finish(fast: false)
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
            return ""
        }
        guard !isCancelled, let nano, let samples = audio?.samples else { return fallback }
        audio = nil
        if let refusal = nano.admitDecode() {
            Self.log.notice("Fast text: \(refusal.description, privacy: .public)")
            return fallback
        }
        let decode = Task { try await nano.transcribe(samples) }
        self.decode = decode
        let text = try? await decode.value
        Self.log.notice("Nano path in \(ContinuousClock.now - started, privacy: .public): \(text?.isEmpty == false ? "Nano text" : "no Nano text", privacy: .public)")
        return text?.isEmpty == false ? text : fallback
    }

    /// Nil when Nano takes the dictation.
    private func appleReason() -> String? {
        guard let nano else { return "no model store" }
        if let refusal = nano.admitDecode() {
            return refusal.description
        }
        return audio == nil ? noAudio : nil
    }

    private func dropAudio(_ reason: String) {
        guard audio != nil else { return }
        audio = nil
        noAudio = reason
    }
}
