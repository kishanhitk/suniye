import Foundation
import NaturalLanguage

/// Rules that turn the stored segments of a meeting into the transcript that
/// people read.
///
/// When the call plays on speakers, the microphone also hears it, so the "You"
/// track repeats words of the "Them" track. The echo filter drops a "You"
/// segment when most of its words are in "Them" segments near it in time.
enum MeetingTranscript {
    /// How far apart in time an echo and its source can be (1.5 s).
    static let echoWindowSamples = 3 * MeetingAudioFormat.sampleRate / 2
    /// The share of a segment's words that must be in the nearby call text.
    static let echoShare = 0.6
    /// The minimum chunk length of the "You" track while the echo filter
    /// runs: a short chunk keeps the user's own words apart from the echo of
    /// the call, so the filter drops only the echo.
    static let echoCheckedChunkSamples = 2 * MeetingAudioFormat.sampleRate

    static func ordered(_ segments: [MeetingSegment]) -> [MeetingSegment] {
        segments.sorted { ($0.audioStart, $0.track) < ($1.audioStart, $1.track) }
    }

    /// The transcript that a reader sees. A final transcript is as its pass
    /// wrote it, filtered, or as the user left it: a second filter could hide
    /// a line that the first one kept. Until the pass of a continuation ends,
    /// its new lines are filtered.
    static func final(_ segments: [MeetingSegment], of record: MeetingRecord) -> [MeetingSegment] {
        record.status.hasFinalTranscript
            ? ordered(segments)
            : filtered(segments, of: record, from: record.recordingStart)
    }

    /// The lines of a pass that a transcript keeps: no echo of the call, and
    /// no line that reaches past the end of the call that the meeting
    /// followed. The lines before `boundary` are final and stay as they are.
    static func filtered(_ segments: [MeetingSegment], of record: MeetingRecord, from boundary: Int) -> [MeetingSegment] {
        let earlier = segments.filter { $0.audioStart < boundary }
        let new = segments.filter { $0.audioStart >= boundary }
        let kept = record.transcriptEnd.map { end in new.filter { $0.audioEnd <= end } } ?? new
        return ordered(earlier + final(kept, callPlayedOnSpeakers: record.callPlayedOnSpeakers))
    }

    /// Every segment in time order, without the echo segments.
    static func final(_ segments: [MeetingSegment], callPlayedOnSpeakers: Bool) -> [MeetingSegment] {
        guard callPlayedOnSpeakers else { return lines(ofParts: segments) }
        let call = segments.filter { $0.track == .them }
        return lines(ofParts: segments.filter { $0.track == .them || !isEcho($0, call: call) })
    }

    /// In time order, with the parts of one chunk joined where no line of the
    /// other side stands between them.
    static func lines(ofParts segments: [MeetingSegment]) -> [MeetingSegment] {
        joined(segments) { $0.isInTheChunk(of: $1) }
    }

    /// One line per turn (`runs`). `timeline` adds the wall-clock time of each
    /// turn; `speakerLabels` adds who speaks, and is nil when the transcript
    /// does not say who speaks.
    static func turns(
        _ segments: [MeetingSegment],
        timeline: MeetingTimeline?,
        speakerLabels: MeetingSpeakerLabels?
    ) -> [String] {
        runs(segments).map { turn in
            var line = ""
            if let timeline {
                line += "[\(clock(timeline.wallSeconds(forSample: turn.audioStart)))] "
            }
            if let speakerLabels {
                line += "\(speakerLabels.label(turn)): "
            }
            return line + turn.text
        }
    }

    /// The segments in time order, with the segments of one track and one
    /// speaker in a row joined into one.
    static func runs(_ segments: [MeetingSegment]) -> [MeetingSegment] {
        joined(segments) { $0.track == $1.track && $0.speaker == $1.speaker }
    }

    /// The segments in time order. `joins` gets a segment and the one after it.
    private static func joined(_ segments: [MeetingSegment], where joins: (MeetingSegment, MeetingSegment) -> Bool) -> [MeetingSegment] {
        var runs: [(first: MeetingSegment, last: MeetingSegment, texts: [String])] = []
        for segment in ordered(segments) {
            if let run = runs.last, joins(run.last, segment) {
                runs[runs.count - 1].last = segment
                runs[runs.count - 1].texts.append(segment.text)
            } else {
                runs.append((segment, segment, [segment.text]))
            }
        }
        return runs.map { run in
            let text = run.texts.reduce(into: "") { $0 += MeetingAudioChunk.separator(after: $0) + $1 }
            return MeetingSegment(id: run.first.id, track: run.first.track, audioStart: run.first.audioStart, audioEnd: run.last.audioEnd, text: text, speaker: run.first.speaker)
        }
    }

    /// "04:05" under an hour, "1:04:05" from an hour on.
    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let rest = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%02d:%02d", minutes, rest)
    }

    static func isEcho(_ segment: MeetingSegment, call: [MeetingSegment]) -> Bool {
        let spoken = words(in: segment.text)
        guard !spoken.isEmpty else { return false }
        var heard = Set<String>()
        for source in call
            where source.audioEnd + echoWindowSamples >= segment.audioStart
            && source.audioStart <= segment.audioEnd + echoWindowSamples {
            heard.formUnion(words(in: source.text))
        }
        let repeated = spoken.filter(heard.contains).count
        return Double(repeated) >= echoShare * Double(spoken.count)
    }

    static func words(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex ..< text.endIndex).map { text[$0].lowercased() }
    }

    static func wordCount(of segments: [MeetingSegment]) -> Int {
        segments.reduce(0) { $0 + words(in: $1.text).count }
    }
}
