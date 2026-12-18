import Foundation
import SuniyeAnalytics

/// One Ask as the app schedules it: the input is fixed when the user asks,
/// and the engine too.
struct MeetingAskSubmission: Identifiable, Sendable {
    let id = UUID()
    let meetingID: UUID
    let request: MeetingAskRequest
    let input: MeetingAskInput
    let engine: MeetingSummaryEngine
    /// What the answer read, so that its page can tell when the text changes.
    let notesDigest: String
    let transcriptDigest: String
    let started = ContinuousClock.now

    init(meetingID: UUID, request: MeetingAskRequest, segments: [MeetingSegment], record: MeetingRecord, notes: String, engine: MeetingSummaryEngine) {
        self.init(
            meetingID: meetingID,
            request: request,
            input: MeetingAskInput(segments: segments, record: record, notes: notes),
            engine: engine,
            notesDigest: MeetingTextDigest.notes(notes),
            transcriptDigest: MeetingTextDigest.transcript(segments)
        )
    }

    private init(meetingID: UUID, request: MeetingAskRequest, input: MeetingAskInput, engine: MeetingSummaryEngine, notesDigest: String, transcriptDigest: String) {
        self.meetingID = meetingID
        self.request = request
        self.input = input
        self.engine = engine
        self.notesDigest = notesDigest
        self.transcriptDigest = transcriptDigest
    }

    /// The same request and input, asked again, on `engine`.
    func again(on engine: MeetingSummaryEngine? = nil) -> MeetingAskSubmission {
        MeetingAskSubmission(
            meetingID: meetingID,
            request: request,
            input: input,
            engine: engine ?? self.engine,
            notesDigest: notesDigest,
            transcriptDigest: transcriptDigest
        )
    }
}

/// The last answer of a meeting, as `answer.json` keeps it.
struct MeetingSavedAnswer: Codable, Equatable, Sendable {
    let request: MeetingAskRequest
    let answer: MeetingAnswer
    let engine: MeetingSummaryEngine
    let date: Date
    private(set) var notesDigest: String
    let transcriptDigest: String
    /// The "Them" label that the lines had; nil with no call track.
    let them: String?

    init(_ submission: MeetingAskSubmission, answer: MeetingAnswer, date: Date) {
        request = submission.request
        self.answer = answer
        engine = submission.engine
        self.date = date
        notesDigest = submission.notesDigest
        transcriptDigest = submission.transcriptDigest
        them = submission.input.speakerLabels?.them
    }

    /// What changed after the answer. A line that a cite cannot find any
    /// more is a change of the transcript.
    func changes(notes: String, segments: [MeetingSegment], speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryChanges {
        var changes: MeetingSummaryChanges = []
        if MeetingTextDigest.notes(notes) != notesDigest {
            changes.insert(.notes)
        }
        if MeetingTextDigest.transcript(segments) != transcriptDigest
            || speakerLabels?.them != them
            || answer.sentences.contains(where: { $0.cite.map { $0.segment(in: segments) == nil } ?? false }) {
            changes.insert(.transcript)
        }
        return changes
    }

    /// After Add to Notes: the notes with the answer in them are the notes
    /// that the answer read, when the notes before were.
    func addedToNotes(before: String, after: String) -> MeetingSavedAnswer {
        guard MeetingTextDigest.notes(before) == notesDigest else { return self }
        var answer = self
        answer.notesDigest = MeetingTextDigest.notes(after)
        return answer
    }
}

/// A failed Ask, which Try Again and Ask on this Mac send again.
struct MeetingAskFailure {
    let submission: MeetingAskSubmission
    let error: MeetingAnswerError
}

extension MeetingAnswerError {
    func cause(hosted: Bool) -> String {
        switch self {
        case .questionTooLong: "The question is too long."
        case .meetingTooLong: "This meeting is too long to ask about."
        case let .failed(failure): failure.cause(hosted: hosted)
        }
    }

    /// The buttons under a failed Ask, the main one first. The same request
    /// fails again when it is too long, so it gets no Try Again.
    func actions(hosted: Bool, canRunOnThisMac: Bool) -> [MeetingSummaryFailureAction] {
        switch self {
        case .questionTooLong, .meetingTooLong: []
        case let .failed(failure): MeetingSummaryFailureAction.actions(for: failure, hosted: hosted, canRunOnThisMac: canRunOnThisMac)
        }
    }
}

extension MeetingAnswer {
    /// The answer as text, each time before its sentence's end mark as
    /// "(00:30)".
    var plainText: String {
        sentences.map { sentence in
            guard let cite = sentence.cite else { return sentence.text }
            let (words, end) = sentence.parts
            return "\(words) (\(cite.time))\(end)"
        }
        .joined(separator: " ")
    }
}

extension MeetingAnswer.Sentence {
    /// The words, and the end mark that the time goes before; "" when the
    /// sentence has none.
    var parts: (words: String, end: String) {
        guard let last = text.last, ".!?".contains(last) else { return (text, "") }
        return (String(text.dropLast()), String(last))
    }
}

extension MeetingAnswer.Cite {
    /// "00:30", as the line showed it.
    var time: String {
        MeetingTranscript.clock(Double(seconds))
    }
}
