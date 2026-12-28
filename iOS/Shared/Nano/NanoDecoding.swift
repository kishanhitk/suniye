/// Why Nano does not decode a dictation.
enum NanoRefusal: CustomStringConvertible {
    case absent
    case loading
    case aside
    case busy
    case memory(available: Int)

    var description: String {
        switch self {
        case .absent: "not loaded"
        case .loading: "loading"
        case .aside: "set aside"
        case .busy: "a decode runs"
        case .memory(let available): "\(available >> 20) MiB free"
        }
    }
}

/// Core ML Nano as a dictation sees it: in the keyboard with its memory gates, and in the app.
protocol NanoDecoding: AnyObject {
    /// Samples are worth keeping: Nano can be ready when the dictation stops.
    var wantsSamples: Bool { get }
    /// Nil when Nano can decode now, or why not.
    func admitDecode() -> NanoRefusal?
    /// The text of one clip of up to `NanoModel.maxSamples` at 16 kHz, or nil when there is none.
    /// Throws `CancellationError` when the calling task is cancelled.
    func transcribe(_ samples: [Int16]) async throws -> String?
}

extension CohereLoopRule.Decoded {
    /// The text, or nil when the loop rule had to cut the clip in halves and can have dropped one.
    var wholeText: String? {
        if case .halves = search { nil } else { text }
    }
}
