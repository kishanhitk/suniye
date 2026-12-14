import Foundation

/// How loud the microphone is, for the indicator's meters.
enum AudioLevelMeter {
    private static let gain: Float = 14
    /// Loudness of digital silence, dBFS.
    static let silentLoudness: Float = -120

    /// An RMS as dBFS, for the listening dots. Never NaN: a non-finite RMS
    /// reads as silence.
    static func loudness(rms: Float) -> Float {
        guard rms.isFinite else { return silentLoudness }
        return max(20 * log10(max(rms, 0) + 1e-6), silentLoudness)
    }

    /// Maps a block's RMS to the 0...1 level that the meters draw.
    static func level(rms: Float) -> Float {
        min(max(rms * gain, 0), 1)
    }
}
