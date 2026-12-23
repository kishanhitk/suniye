import Foundation

/// Samples `start ..< end` of one track's audio file.
struct MeetingAudioChunk: Equatable, Sendable {
    /// The sound between two pauses in which the other side can reply.
    struct Part: Equatable, Sendable {
        /// Where its first sound starts.
        let start: Int
        /// The share of the chunk's sound that is before it.
        let soundBefore: Double
    }

    /// How much nearer a place after a punctuation mark counts, as a share of
    /// the text: most pauses come after one.
    private static let markAdvantage = 0.1
    private static let marksBeforeNoSpace: Set<Character> = ["。", "？", "！", "、", "，"]

    let track: MeetingTrack
    let start: Int
    let end: Int
    /// Empty when no 100 ms window rose above `MeetingAudioFormat.silenceLevel`.
    let parts: [Part]

    /// The segments of the chunk's text, one for each part that gets words.
    /// People speak at a nearly even speed, so a part starts at the word that
    /// has the same share of the characters before it as the part has of the
    /// sound. A part with only a noise can get no words.
    func segments(of text: String) -> [MeetingSegment] {
        let words = Self.words(of: text)
        let characters = Double(words.reduce(0) { $0 + $1.count })
        let sharesBefore = words.reduce(into: [0.0]) { shares, word in
            shares.append(shares[shares.count - 1] + Double(word.count) / characters)
        }
        func distance(from part: Part, to word: Int) -> Double {
            let followsMark = word > 0 && word < words.count && words[word - 1].last?.isPunctuation == true
            return abs(sharesBefore[word] - part.soundBefore) - (followsMark ? Self.markAdvantage : 0)
        }
        var segments: [MeetingSegment] = []
        var wordsEnd = words.count
        var audioEnd = end
        for part in parts.reversed() {
            let first = part == parts.first ? 0 : (0 ... wordsEnd).min { distance(from: part, to: $0) < distance(from: part, to: $1) } ?? 0
            guard first < wordsEnd else { continue }
            segments.append(MeetingSegment(
                id: UUID(),
                track: track,
                audioStart: part.start,
                audioEnd: audioEnd,
                text: String(text[words[first].startIndex ..< words[wordsEnd - 1].endIndex]),
                chunkEnd: first > 0 || wordsEnd < words.count ? end : nil
            ))
            wordsEnd = first
            audioEnd = part.start
        }
        return segments.reversed()
    }

    /// Chinese and Japanese have no spaces between words: there, a word is the
    /// text up to these marks.
    private static func words(of text: String) -> [Substring] {
        var words: [Substring] = []
        for spaced in text.split(whereSeparator: \.isWhitespace) {
            var rest = spaced
            while let mark = rest.firstIndex(where: marksBeforeNoSpace.contains),
                  let next = rest[mark...].firstIndex(where: { !marksBeforeNoSpace.contains($0) }) {
                words.append(rest[..<next])
                rest = rest[next...]
            }
            words.append(rest)
        }
        return words
    }

    /// What stands between a text and the words that follow it.
    static func separator(after text: String) -> String {
        guard let last = text.last, !marksBeforeNoSpace.contains(last) else { return "" }
        return " "
    }
}

/// Cuts one track into chunks while the meeting records. A chunk ends at the
/// first pause after the minimum length that `append` gets, or, at
/// `maximumSamples`, at the quietest window of its last `cutSearchSamples`,
/// so a cut rarely splits a word. Chunks follow each other with no gap and
/// no overlap.
struct MeetingSegmenter {
    static let minimumSamples = 6 * MeetingAudioFormat.sampleRate
    static let maximumSamples = 12 * MeetingAudioFormat.sampleRate
    /// 100 ms.
    static let windowSamples = MeetingAudioFormat.sampleRate / 10
    static let cutSearchSamples = 5 * MeetingAudioFormat.sampleRate
    /// Three quiet windows in a row (300 ms) make a pause.
    static let pauseWindows = 3
    /// A short reply with the gaps around it takes at least 500 ms, so a
    /// shorter pause does not start a new part of a chunk.
    static let partPauseWindows = 5
    /// A window is quiet below a tenth (-20 dB) of the chunk's loudest window,
    /// and always below `MeetingAudioFormat.silenceLevel`.
    static let quietRatio: Float = 0.1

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
    mutating func append(_ samples: [Float], at position: Int, minimum: Int) -> [MeetingAudioChunk] {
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
            while let chunk = nextChunk(minimum: minimum) {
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

    private mutating func nextChunk(minimum: Int) -> MeetingAudioChunk? {
        while (levels.count + 1) * Self.windowSamples <= pending.count {
            let window = levels.count * Self.windowSamples ..< (levels.count + 1) * Self.windowSamples
            let level = MeetingAudioFormat.rms(pending[window])
            levels.append(level)
            loudest = max(loudest, level)
            quietRun = level < Self.quietLevel(besideLoudest: loudest) ? quietRun + 1 : 0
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
        let parts = Self.parts(in: windows).map { window, soundBefore in
            MeetingAudioChunk.Part(start: pendingStart + window * Self.windowSamples, soundBefore: soundBefore)
        }
        let chunk = MeetingAudioChunk(track: track, start: pendingStart, end: pendingStart + position, parts: parts)
        pending.removeFirst(position)
        pendingStart += position
        levels = []
        loudest = 0
        quietRun = 0
        return chunk
    }

    /// The first window of each part of a chunk with these levels, and the
    /// share of the chunk's sound before it.
    private static func parts(in levels: [Float]) -> [(window: Int, soundBefore: Double)] {
        let quiet = quietLevel(besideLoudest: levels.max() ?? 0)
        let sound = levels.indices.filter { levels[$0] >= quiet }
        return sound.enumerated().compactMap { count, window in
            guard count == 0 || window - sound[count - 1] > partPauseWindows else { return nil }
            // The first consonant of a word can be quiet beside its vowel.
            let hasOnset = window > 0 && levels[window - 1] >= MeetingAudioFormat.silenceLevel
            return (hasOnset ? window - 1 : window, Double(count) / Double(sound.count))
        }
    }

    private static func quietLevel(besideLoudest loudest: Float) -> Float {
        max(MeetingAudioFormat.silenceLevel, loudest * quietRatio)
    }
}
