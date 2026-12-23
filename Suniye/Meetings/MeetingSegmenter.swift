import Foundation

/// Samples `start ..< end` of one track's audio file.
struct MeetingAudioChunk: Equatable, Sendable {
    let track: MeetingTrack
    let start: Int
    let end: Int
    /// Where its first sound starts, which is the time of its line; nil when
    /// no 100 ms window rose above `MeetingAudioFormat.silenceLevel`.
    let soundStart: Int?
}

/// Cuts one track into chunks while the meeting records. A chunk ends at the
/// first pause after the minimum length that `append` gets, or, at
/// `maximumSamples`, at the quietest window of its last `cutSearchSamples`,
/// so a cut rarely splits a word. After `minimumTurnSamples` it also ends at
/// a pause in which the other side speaks, so a chunk rarely holds the words
/// before a reply and the words after it. Chunks follow each other with no
/// gap and no overlap.
struct MeetingSegmenter {
    static let minimumSamples = 6 * MeetingAudioFormat.sampleRate
    static let maximumSamples = 12 * MeetingAudioFormat.sampleRate
    static let minimumTurnSamples = 2 * MeetingAudioFormat.sampleRate
    /// 100 ms.
    static let windowSamples = MeetingAudioFormat.sampleRate / 10
    static let cutSearchSamples = 5 * MeetingAudioFormat.sampleRate
    /// Three quiet windows in a row (300 ms) make a pause.
    static let pauseWindows = 3
    /// A window is quiet below a tenth (-20 dB) of the chunk's loudest window,
    /// and always below `MeetingAudioFormat.silenceLevel`.
    static let quietRatio: Float = 0.1
    /// The first consonant of a word can be quiet beside its vowel: the first
    /// sound of a chunk starts up to this many windows before the first
    /// window that is not quiet, but not in silence.
    static let onsetWindows = 2

    let track: MeetingTrack
    private var pending: [Float] = []
    private var pendingStart: Int
    /// The level of each analyzed window of the chunk in progress.
    private var levels: [Float] = []
    private var loudest: Float = 0
    private var quietRun = 0

    init(track: MeetingTrack, startPosition: Int = 0) {
        self.track = track
        pendingStart = startPosition
    }

    /// No line of the audio that is in no chunk yet can start before this
    /// position; nil when there is no such audio.
    var unresolvedStart: Int? {
        guard !pending.isEmpty else { return nil }
        let silentWindows = levels.firstIndex { $0 >= MeetingAudioFormat.silenceLevel } ?? levels.count
        return pendingStart + silentWindows * Self.windowSamples
    }

    /// `position` is where `samples` start in the track's file. Audio that does
    /// not continue the chunk in progress ends that chunk first.
    /// `otherSideSpeaks` tells whether another track has speech in a range.
    mutating func append(
        _ samples: [Float],
        at position: Int,
        minimum: Int,
        otherSideSpeaks: (Range<Int>) -> Bool
    ) -> [MeetingAudioChunk] {
        var chunks: [MeetingAudioChunk] = []
        if position != pendingStart + pending.count {
            if let chunk = flush() {
                chunks.append(chunk)
            }
            pendingStart = position
        }
        // In steps, so a long block of silence does not make `pending` long.
        for start in stride(from: 0, to: samples.count, by: Self.maximumSamples) {
            pending += samples[start ..< min(start + Self.maximumSamples, samples.count)]
            while let chunk = nextChunk(minimum: minimum, otherSideSpeaks: otherSideSpeaks) {
                chunks.append(chunk)
            }
        }
        return chunks
    }

    /// Ends the chunk in progress, for a pause or the end of the meeting.
    mutating func flush() -> MeetingAudioChunk? {
        guard !pending.isEmpty else { return nil }
        return cut(at: pending.count)
    }

    private mutating func nextChunk(minimum: Int, otherSideSpeaks: (Range<Int>) -> Bool) -> MeetingAudioChunk? {
        while (levels.count + 1) * Self.windowSamples <= pending.count {
            let window = levels.count * Self.windowSamples ..< (levels.count + 1) * Self.windowSamples
            let level = MeetingAudioFormat.rms(pending[window])
            levels.append(level)
            loudest = max(loudest, level)
            if level < Self.quietLevel(besideLoudest: loudest) {
                quietRun += 1
            } else {
                if let turnCut = turnCut(before: window.lowerBound, otherSideSpeaks: otherSideSpeaks) {
                    return cut(at: turnCut)
                }
                quietRun = 0
            }
            // Silence counts as one long pause, so a silent track still moves
            // forward in steps of the minimum.
            if quietRun >= Self.pauseWindows, window.upperBound >= minimum {
                return cut(at: window.upperBound)
            }
            if window.upperBound >= Self.maximumSamples {
                return cut(at: quietestCut())
            }
        }
        return nil
    }

    /// Where the chunk ends when the other side spoke in the quiet windows
    /// before `position`: `pauseWindows` after the last sound, not before
    /// `minimumTurnSamples`, and at least `onsetWindows` before the next words.
    private func turnCut(before position: Int, otherSideSpeaks: (Range<Int>) -> Bool) -> Int? {
        guard quietRun < levels.count - 1 else { return nil }
        let quietStart = position - quietRun * Self.windowSamples
        let cut = max(quietStart + Self.pauseWindows * Self.windowSamples, Self.minimumTurnSamples)
        guard cut <= position - Self.onsetWindows * Self.windowSamples,
              otherSideSpeaks(pendingStart + quietStart ..< pendingStart + position)
        else { return nil }
        return cut
    }

    /// The start of the quietest window in the last `cutSearchSamples` of a
    /// full chunk, the final window left out.
    private func quietestCut() -> Int {
        let first = (Self.maximumSamples - Self.cutSearchSamples) / Self.windowSamples
        let quietest = (first ..< levels.count - 1).min { levels[$0] < levels[$1] } ?? first
        return quietest * Self.windowSamples
    }

    /// Returns `pending[..<position]` as a chunk and analyzes the rest again
    /// as the start of the next chunk.
    private mutating func cut(at position: Int) -> MeetingAudioChunk {
        let windows = stride(from: 0, to: position, by: Self.windowSamples).map { start in
            MeetingAudioFormat.rms(pending[start ..< min(start + Self.windowSamples, position)])
        }
        let chunk = MeetingAudioChunk(
            track: track,
            start: pendingStart,
            end: pendingStart + position,
            soundStart: Self.firstSound(in: windows).map { pendingStart + $0 * Self.windowSamples }
        )
        pending.removeFirst(position)
        pendingStart += position
        levels = []
        loudest = 0
        quietRun = 0
        return chunk
    }

    /// The window where the first sound of `levels` starts; nil when all of
    /// them are silent.
    private static func firstSound(in levels: [Float]) -> Int? {
        let quiet = quietLevel(besideLoudest: levels.max() ?? 0)
        guard var first = levels.firstIndex(where: { $0 >= quiet }) else { return nil }
        let earliest = max(0, first - onsetWindows)
        while first > earliest, levels[first - 1] >= MeetingAudioFormat.silenceLevel {
            first -= 1
        }
        return first
    }

    private static func quietLevel(besideLoudest loudest: Float) -> Float {
        max(MeetingAudioFormat.silenceLevel, loudest * quietRatio)
    }
}
