import Foundation
import SuniyeAnalytics

/// The measures of one dictation for `dictation_completed`: counts, times and the models that ran.
/// Never the text.
struct DictationRecord {
    private let source: DictationSource
    private let destination: DictationDestination
    private let insertion: InsertionMethod
    private var started = ContinuousClock.now
    private var stopped: ContinuousClock.Instant?
    private var transcribing: ContinuousClock.Instant?
    private var transcribed: ContinuousClock.Instant?
    private var appleReason: ASRFallback?
    private var formatting: ContinuousClock.Instant?
    private var formatted: ContinuousClock.Instant?
    private var formatFallback: CleanupFallbackReason?

    /// The audio starts now, or at `listening()` when the microphone starts after the record.
    init(source: DictationSource, destination: DictationDestination, insertion: InsertionMethod) {
        self.source = source
        self.destination = destination
        self.insertion = insertion
    }

    mutating func listening() {
        guard stopped == nil else { return }
        started = .now
    }

    mutating func stop() {
        stopped = .now
    }

    /// The speech models start on the last of the audio.
    mutating func startTranscribing() {
        transcribing = .now
    }

    /// `appleReason`: why Apple Speech wrote the text, nil when Nano wrote it.
    mutating func transcribed(appleReason: ASRFallback?) {
        transcribed = .now
        self.appleReason = appleReason
    }

    mutating func startFormatting() {
        formatting = .now
    }

    /// `fallback`: why the text stayed as it was dictated, nil when Magic Format formatted it.
    mutating func formatted(fallback: CleanupFallbackReason?) {
        formatted = .now
        formatFallback = fallback
    }

    /// The event for the text of the dictation, now that it is done.
    func completed(_ text: String) -> AnalyticsEvent {
        let nano = appleReason == nil
        return .dictationCompleted(DictationMetrics(
            wordCount: Self.words(in: text),
            charCount: text.count,
            audioDurationMs: Self.milliseconds(from: started, to: stopped) ?? 0,
            source: source,
            destination: destination,
            asrModel: nano ? .nanoModel : SafeLabel("appleSpeech"),
            asrFamily: SafeLabel(nano ? "cohereTranscribeCoreML" : "appleSpeech"),
            asrFallback: appleReason,
            language: SafeLabel("en"),
            wasLLMPolished: formatted != nil && formatFallback == nil,
            cleanupProvider: formatting == nil ? nil : .appleFoundationModels,
            cleanupFallbackReason: formatFallback,
            insertionMethod: insertion,
            targetCategory: nil,
            latency: DictationMetrics.Latency(
                asrProcessingMs: Self.milliseconds(from: transcribing, to: transcribed),
                llmTotalMs: Self.milliseconds(from: formatting, to: formatted),
                endToEndMs: Self.milliseconds(from: stopped, to: .now)
            )
        ))
    }

    private static func words(in text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .localized]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    private static func milliseconds(from start: ContinuousClock.Instant?, to end: ContinuousClock.Instant?) -> Int? {
        guard let start, let end else { return nil }
        return (end - start).milliseconds
    }
}

extension Duration {
    /// In whole milliseconds, for analytics.
    var milliseconds: Int {
        Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }
}

extension SafeLabel {
    /// Core ML Nano, the model that the keyboard and the app download.
    static let nanoModel = SafeLabel("cohereTranscribe2Nano")
}

extension ASRFallback {
    init(_ refusal: NanoRefusal) {
        switch refusal {
        case .absent: self = .notLoaded
        case .loading: self = .loading
        case .aside: self = .setAside
        case .busy: self = .busy
        case .memory: self = .memory
        }
    }
}
