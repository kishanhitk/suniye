import Foundation
import NaturalLanguage

/// The text that the text recognition read in a snapshot of the call window.
nonisolated struct MeetingScreenText: Equatable, Sendable {
    static let maximumWords = 150
    static let maximumCharacters = 1200

    let position: Int
    /// At most `maximumWords` words and `maximumCharacters` characters, cut
    /// after a whole word, so its case, dates and punctuation stay.
    let text: String

    init(position: Int, text: String) {
        self.position = position
        self.text = Self.cut(text)
    }

    /// The screen texts of `snapshots`, off the main actor: a meeting can
    /// have 200.
    @concurrent
    static func texts(of snapshots: [MeetingSnapshot]) async throws -> [MeetingScreenText] {
        try snapshots.map { snapshot in
            try Task.checkCancellation()
            return MeetingScreenText(position: snapshot.position, text: snapshot.text)
        }
    }

    private static func cut(_ text: String) -> String {
        let limit = text.index(text.startIndex, offsetBy: maximumCharacters, limitedBy: text.endIndex) ?? text.endIndex
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var end = text.startIndex
        var words = 0
        var fits = true
        tokenizer.enumerateTokens(in: text.startIndex ..< text.endIndex) { range, _ in
            guard words < maximumWords, range.upperBound <= limit else {
                fits = false
                return false
            }
            words += 1
            end = range.upperBound
            return true
        }
        return fits && limit == text.endIndex ? text : String(text[..<end])
    }
}

/// A line of the transcript in a summary request: speech, or the text of a
/// snapshot at its time.
enum MeetingSummaryLine: Sendable {
    case speech(MeetingSegment)
    case screen(MeetingScreenText)

    static let screenLabel = "Screen text"

    /// The segments in time order, each screen text before the first segment
    /// that starts at or after it.
    static func merged(_ segments: [MeetingSegment], screens: [MeetingScreenText]) -> [MeetingSummaryLine] {
        var waiting = screens.sorted { $0.position < $1.position }[...]
        var lines: [MeetingSummaryLine] = []
        for segment in MeetingTranscript.ordered(segments) {
            while let screen = waiting.first, screen.position <= segment.audioStart {
                lines.append(.screen(screen))
                waiting.removeFirst()
            }
            lines.append(.speech(segment))
        }
        return lines + waiting.map(MeetingSummaryLine.screen)
    }

    /// The speech in turns, as `MeetingTranscript.turns` writes them, broken
    /// at each screen text.
    static func transcript(_ lines: [MeetingSummaryLine], speakerLabels: MeetingSpeakerLabels?) -> String {
        var written: [String] = []
        var speech: [MeetingSegment] = []
        for line in lines {
            switch line {
            case let .speech(segment):
                speech.append(segment)
            case let .screen(screen):
                written += MeetingTranscript.turns(speech, timeline: nil, speakerLabels: speakerLabels)
                speech = []
                written.append("\(screenLabel): \(screen.text)")
            }
        }
        written += MeetingTranscript.turns(speech, timeline: nil, speakerLabels: speakerLabels)
        return written.joined(separator: "\n")
    }
}
