import Foundation

/// Decodes a dictation at its pauses while the shortcut is held, so that key up
/// rarely waits for a decode.
///
/// At each pause, the engine decodes the open window: the audio from the
/// window start to `audioAfterSpeech` past the end of the speech, then
/// `zeroPadding` seconds of silence. When no speech follows the last pause,
/// key up uses that decode as the text of the window.
///
/// With `.keepingSentences`, the open window starts after the last kept
/// sentence. The decoder keeps the text of a pause decode when it ends a
/// sentence and the decode at the next pause begins with that whole text and a
/// space. The window then starts at the earlier pause, so that each decode
/// covers only the sentence in progress.
actor DictationPauseDecoder {
    /// Silence that ends a speech segment.
    private static let minimumPause = 0.35
    /// Audio kept after the end of the speech. Shorter than `minimumPause`, so
    /// that the cut falls in the pause and the audio up to it is recorded.
    private static let audioAfterSpeech = 0.3
    /// Silence added after that audio.
    private static let zeroPadding = 1.0
    /// Two VAD windows in a row count as speech after the last pause, so that
    /// a word started just before key up is not lost.
    private static let shortestSpeechAfterPause: Float = 0.032
    /// Without kept sentences the window grows with the dictation. From a
    /// longer window on, the dictation gets no more pause decodes, and key up
    /// decodes the open window.
    private static let longestWindow = 60.0
    /// The pause detector stops after this many seconds in speech. Up to
    /// `minimumPause` of that can be silence, so the speech does not fit in a
    /// window that a pause decode can cover.
    private static let longestSpeech = longestWindow + minimumPause

    /// The text of a dictation and what key up did to get it.
    struct Outcome: Equatable {
        enum KeyUp {
            /// Key up used the text of the last pause decode.
            case reused
            /// Key up decoded the open window.
            case decoded
            /// The decoder stopped, and key up decoded the whole recording.
            case off
        }

        let text: String
        let keyUp: KeyUp
        let pauseDecodes: Int
        let keptSentences: Int
    }

    private struct Window: Equatable {
        let start: Int
        let end: Int
        let padded: Bool
    }

    private struct Detectors {
        let pauses: PauseDetector
        let resampler: StreamingResampler
        let speech: SpeechDetector
    }

    private let transcriber: TranscriptionServiceProtocol
    /// The capture rate of the samples that `start` reads.
    private let sampleRate: Int
    private let decoding: PauseDecoding

    private var detectors: Detectors?
    private var read: (@Sendable (Int) async -> AudioSampleSnapshot?)?
    private var readTask: Task<Void, Never>?
    /// The recorded samples from `windowStart` on.
    private var audio: [Float] = []
    private var windowStart = 0
    private var kept: [String] = []
    /// Where the window of the last pause ends.
    private var lastCut: Int?
    private var pendingCut: Int?
    private var latest: (window: Window, text: String)?
    private var inFlight: (window: Window, task: Task<String, Error>)?
    private var pauseDecodes = 0
    private var decodingPauses = false
    private var finishing = false

    init(transcriber: TranscriptionServiceProtocol, sampleRate: Int, decoding: PauseDecoding) {
        self.transcriber = transcriber
        self.sampleRate = sampleRate
        self.decoding = decoding
    }

    /// Reads the capture every 100 ms until `finish` or `cancel`. `read`
    /// returns the samples recorded from the given offset on.
    func start(read: @escaping @Sendable (Int) async -> AudioSampleSnapshot?) {
        guard !finishing else {
            return
        }
        do {
            let modelPath = try SpeechDetector.bundledModelPath()
            detectors = Detectors(
                pauses: try PauseDetector(modelPath: modelPath, minimumPause: Self.minimumPause, longestSpeech: Self.longestSpeech),
                resampler: try StreamingResampler(from: sampleRate, to: SpeechDetector.sampleRate),
                speech: try SpeechDetector(modelPath: modelPath, minimumSpeech: Self.shortestSpeechAfterPause)
            )
        } catch {
            AppLogger.shared.log(.warning, "pause decoder off: \(error.localizedDescription)")
            return
        }
        self.read = read
        readTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else {
                    return
                }
                await self.readNewSamples()
            }
        }
    }

    /// Whether key up should keep recording for the release tail: true unless
    /// the speech ended in a pause and nothing was said after it.
    func needsReleaseTail() async -> Bool {
        await readNewSamples()
        return !finalWindow().padded
    }

    /// The text of the whole dictation. `samples` is all the audio that the
    /// capture recorded.
    func finish(
        samples: [Float],
        sampleRate: Int,
        onProgress: @escaping @Sendable (TranscriptionProgress) -> Void
    ) async throws -> Outcome {
        finishing = true
        readTask?.cancel()
        if detectors != nil {
            if sampleRate != self.sampleRate {
                stop("the capture rate changed")
            } else if samples.count > recorded {
                accept(Array(samples[recorded...]))
            }
        }
        guard detectors != nil else {
            let text = try await transcriber.transcribe(samples: samples, sampleRate: sampleRate, purpose: .final, onProgress: onProgress)
            return outcome(Outcome(text: text, keyUp: .off, pauseDecodes: pauseDecodes, keptSentences: 0), seconds: Double(samples.count) / Double(sampleRate))
        }

        let window = finalWindow()
        if let reused = await reusableText(for: window) {
            inFlight?.task.cancel()
            return dictationOutcome(last: reused, keyUp: .reused, window: window)
        }
        inFlight?.task.cancel()
        let decoded: String
        do {
            decoded = try await transcriber.transcribe(
                samples: input(for: window),
                sampleRate: sampleRate,
                purpose: .final,
                onProgress: onProgress
            )
        } catch is NoSpeechDetected where !kept.isEmpty {
            decoded = ""
        }
        return dictationOutcome(last: decoded, keyUp: .decoded, window: window)
    }

    /// Ends a dictation that has no text: stops the reads and the decodes.
    func cancel() {
        finishing = true
        readTask?.cancel()
        inFlight?.task.cancel()
    }

    // MARK: - Reading

    private var recorded: Int {
        windowStart + audio.count
    }

    private func readNewSamples() async {
        guard let read, !finishing else {
            return
        }
        let offset = recorded
        guard let snapshot = await read(offset), !finishing, detectors != nil else {
            return
        }
        guard snapshot.sampleRate == sampleRate else {
            stop("the capture rate changed")
            return
        }
        // Another read that ran during this one already took the first samples.
        let known = recorded - offset
        if snapshot.samples.count > known {
            accept(Array(snapshot.samples[known...]))
        }
    }

    private func accept(_ samples: [Float]) {
        guard let detectors, !samples.isEmpty else {
            return
        }
        audio.append(contentsOf: samples)
        let speech: [Float]
        do {
            speech = try detectors.resampler.convert(samples)
        } catch {
            stop(error.localizedDescription)
            return
        }
        for end in detectors.pauses.accept(speech) {
            let speechEnd = Int((Double(end) * Double(sampleRate) / Double(SpeechDetector.sampleRate)).rounded())
            lastCut = min(speechEnd + Int(Self.audioAfterSpeech * Double(sampleRate)), recorded)
            pendingCut = lastCut
        }
        if pendingCut != nil, !decodingPauses, !finishing {
            decodingPauses = true
            Task {
                await decodePauses()
            }
        }
    }

    /// Key up then decodes the whole recording, as it does without this decoder.
    private func stop(_ reason: String) {
        AppLogger.shared.log(.warning, "pause decoder stopped: \(reason)")
        detectors = nil
        readTask?.cancel()
        inFlight?.task.cancel()
    }

    /// The window that key up decodes: up to the last pause when no speech
    /// came after it, else up to the end of the recording.
    private func finalWindow() -> Window {
        guard let detectors, let cut = lastCut, !detectors.pauses.isInSpeech,
              !hasSpeech(after: cut, check: detectors.speech) else {
            return Window(start: windowStart, end: recorded, padded: false)
        }
        return Window(start: windowStart, end: cut, padded: true)
    }

    /// The speech check raises quiet audio first, so it hears a quiet word
    /// that the pause detector missed.
    private func hasSpeech(after cut: Int, check: SpeechDetector) -> Bool {
        guard recorded > cut else {
            return false
        }
        guard let after = try? AudioResampler.resample(Array(slice(cut ..< recorded)), from: sampleRate, to: SpeechDetector.sampleRate) else {
            return true
        }
        return check.containsSpeech(after)
    }

    // MARK: - Decoding

    private func decodePauses() async {
        defer {
            decodingPauses = false
        }
        while !finishing, detectors != nil, let cut = pendingCut {
            pendingCut = nil
            guard Double(cut - windowStart) <= Self.longestWindow * Double(sampleRate) else {
                continue
            }
            let window = Window(start: windowStart, end: cut, padded: true)
            guard let text = await decode(window), !finishing else {
                continue
            }
            guard decoding == .keepingSentences, let previous = latest, previous.window.start == window.start,
                  Self.endsSentence(previous.text), text.hasPrefix(previous.text + " ") else {
                latest = (window, text)
                continue
            }
            kept.append(previous.text)
            audio.removeFirst(previous.window.end - windowStart)
            windowStart = previous.window.end
            latest = nil
            pendingCut = pendingCut ?? cut
        }
    }

    private func decode(_ window: Window) async -> String? {
        let transcriber = transcriber
        let samples = input(for: window)
        let sampleRate = sampleRate
        let task = Task {
            try await transcriber.transcribe(samples: samples, sampleRate: sampleRate, purpose: .pause)
        }
        inFlight = (window, task)
        pauseDecodes += 1
        defer {
            if inFlight?.window == window {
                inFlight = nil
            }
        }
        do {
            return try await task.value
        } catch is CancellationError {
            return nil
        } catch {
            AppLogger.shared.log(.warning, "pause decode failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// The text of a pause decode of `window`, finished or still running. An
    /// empty text is not reused: the final decode decides whether the
    /// dictation had speech.
    private func reusableText(for window: Window) async -> String? {
        guard window.padded else {
            return nil
        }
        if let latest, latest.window == window {
            return latest.text.isEmpty ? nil : latest.text
        }
        guard let inFlight, inFlight.window == window, let text = try? await inFlight.task.value else {
            return nil
        }
        return text.isEmpty ? nil : text
    }

    private func slice(_ range: Range<Int>) -> ArraySlice<Float> {
        audio[(range.lowerBound - windowStart) ..< (range.upperBound - windowStart)]
    }

    private func input(for window: Window) -> [Float] {
        var samples = Array(slice(window.start ..< window.end))
        if window.padded {
            samples.append(contentsOf: repeatElement(0, count: Int(Self.zeroPadding * Double(sampleRate))))
        }
        return samples
    }

    /// The model wrote a space after each kept sentence, so a space joins them.
    private func dictationOutcome(last: String, keyUp: Outcome.KeyUp, window: Window) -> Outcome {
        let text = (last.isEmpty ? kept : kept + [last]).joined(separator: " ")
        return outcome(
            Outcome(text: text, keyUp: keyUp, pauseDecodes: pauseDecodes, keptSentences: kept.count),
            seconds: Double(window.end - window.start) / Double(sampleRate)
        )
    }

    /// `seconds` is the length of the audio that key up decoded or reused.
    private func outcome(_ outcome: Outcome, seconds: Double) -> Outcome {
        AppLogger.shared.log(
            .info,
            String(
                format: "dictation pause decoder keyUp=%@ kept=%d decodes=%d window=%.2fs",
                String(describing: outcome.keyUp),
                outcome.keptSentences,
                outcome.pauseDecodes,
                seconds
            )
        )
        return outcome
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last(where: { !"\"')]".contains($0) }) else {
            return false
        }
        return ".?!".contains(last)
    }
}
