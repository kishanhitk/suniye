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
    /// The digest of the lines that it read: the lines of `interval` when
    /// it has one.
    let transcriptDigest: String
    /// For "Shorter summary": the summary that it read.
    let summaryDigest: String?
    /// The part of the recording that it read, for an Ask while the meeting
    /// records and for "What did I miss?"; nil for the whole transcript.
    let interval: MeetingAskInterval?
    /// The end, in samples, of the last line that it read; nil with no line.
    let readThrough: Int?
    let started = ContinuousClock.now

    /// `segments`: the transcript as the page shows it; the Ask reads the
    /// lines of `interval` when it has one. "What did I miss?" reads no
    /// notes. `summary` is the summary's body, for "Shorter summary" only.
    init(meetingID: UUID, request: MeetingAskRequest, segments: [MeetingSegment], record: MeetingRecord, notes: String, summary: String?, interval: MeetingAskInterval?, engine: MeetingSummaryEngine) {
        let read = MeetingAskInterval.lines(of: segments, in: interval)
        let notes = request == .missed ? "" : notes
        self.init(
            meetingID: meetingID,
            request: request,
            input: MeetingAskInput(segments: read, record: record, notes: notes, summary: summary),
            engine: engine,
            notesDigest: MeetingTextDigest.notes(notes),
            transcriptDigest: MeetingTextDigest.transcript(read),
            summaryDigest: summary.map(MeetingTextDigest.text),
            interval: interval,
            readThrough: read.map(\.audioEnd).max()
        )
    }

    private init(
        meetingID: UUID,
        request: MeetingAskRequest,
        input: MeetingAskInput,
        engine: MeetingSummaryEngine,
        notesDigest: String,
        transcriptDigest: String,
        summaryDigest: String?,
        interval: MeetingAskInterval?,
        readThrough: Int?
    ) {
        self.meetingID = meetingID
        self.request = request
        self.input = input
        self.engine = engine
        self.notesDigest = notesDigest
        self.transcriptDigest = transcriptDigest
        self.summaryDigest = summaryDigest
        self.interval = interval
        self.readThrough = readThrough
    }

    /// The same request and input, asked again, on `engine`.
    func again(on engine: MeetingSummaryEngine? = nil) -> MeetingAskSubmission {
        MeetingAskSubmission(
            meetingID: meetingID,
            request: request,
            input: input,
            engine: engine ?? self.engine,
            notesDigest: notesDigest,
            transcriptDigest: transcriptDigest,
            summaryDigest: summaryDigest,
            interval: interval,
            readThrough: readThrough
        )
    }

    /// It read a line that ends after `cut`.
    func readsPast(_ cut: Int) -> Bool {
        readThrough.map { $0 > cut } ?? false
    }
}

/// The new summary of "Shorter summary", which the page shows until the
/// user replaces the summary with it or closes it. It is never saved.
struct MeetingSummaryProposal {
    let submission: MeetingAskSubmission
    /// The new summary body, with the notes lines word for word.
    let body: String

    /// The summary or the notes changed after the proposal read them.
    func isStale(summary: String?, notes: String) -> Bool {
        summary.map(MeetingTextDigest.text) != submission.summaryDigest || MeetingTextDigest.notes(notes) != submission.notesDigest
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
    let interval: MeetingAskInterval?
    let readThrough: Int?

    init(_ submission: MeetingAskSubmission, answer: MeetingAnswer, date: Date) {
        request = submission.request
        self.answer = answer
        engine = submission.engine
        self.date = date
        notesDigest = submission.notesDigest
        transcriptDigest = submission.transcriptDigest
        them = submission.input.speakerLabels?.them
        interval = submission.interval
        readThrough = submission.readThrough
    }

    /// The answer read no transcript line.
    var readNoLines: Bool {
        transcriptDigest == MeetingTextDigest.transcript([])
    }

    /// It read a line that ends after `cut`.
    func readsPast(_ cut: Int) -> Bool {
        readThrough.map { $0 > cut } ?? false
    }

    /// What changed after the answer. A line that a cite cannot find any
    /// more is a change of the transcript. An answer with an interval
    /// compares the lines of its interval only, so a transcript that goes
    /// on after it is no change. "What did I miss?" reads no notes.
    func changes(notes: String, segments: [MeetingSegment], speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryChanges {
        var changes: MeetingSummaryChanges = []
        if request != .missed, MeetingTextDigest.notes(notes) != notesDigest {
            changes.insert(.notes)
        }
        if MeetingTextDigest.transcript(MeetingAskInterval.lines(of: segments, in: interval)) != transcriptDigest
            || speakerLabels?.them != them
            || answer.sentences.contains(where: { $0.cite.map { $0.segment(in: segments) == nil } ?? false }) {
            changes.insert(.transcript)
        }
        return changes
    }

    /// After Add to Notes: the notes with the answer in them are the notes
    /// that the answer read, when the notes before were. "What did I miss?"
    /// reads no notes.
    func addedToNotes(before: String, after: String) -> MeetingSavedAnswer {
        guard request != .missed, MeetingTextDigest.notes(before) == notesDigest else { return self }
        var answer = self
        answer.notesDigest = MeetingTextDigest.notes(after)
        return answer
    }
}

/// What an Ask ends with: an answer, for "Shorter summary" the new summary
/// body, or the answer of Ask your meetings.
enum MeetingAskOutput: Sendable {
    case answer(MeetingAnswerResult)
    case proposal(String)
    case library(MeetingLibraryResult)
}

/// One Ask of Ask your meetings: the question or "All meetings" recipe, the
/// finished meetings when the user asked, and the engine.
struct MeetingLibrarySubmission: Identifiable, Sendable {
    let id = UUID()
    let request: MeetingLibraryRequest
    let meetings: [MeetingLibraryMeeting]
    let engine: MeetingSummaryEngine
    let index: MeetingIndex
    /// The last index write when the user asked: the Ask reads the index
    /// after it.
    let indexWrite: Int
    let now: Date
    let started = ContinuousClock.now
}

/// The Ask in the one Ask slot of `MeetingModelWork`.
enum MeetingAskWork: Sendable {
    case meeting(MeetingAskSubmission)
    case library(MeetingLibrarySubmission)

    var id: UUID {
        switch self {
        case let .meeting(submission): submission.id
        case let .library(submission): submission.id
        }
    }

    var engine: MeetingSummaryEngine {
        switch self {
        case let .meeting(submission): submission.engine
        case let .library(submission): submission.engine
        }
    }
}

/// The answer of Ask your meetings, which the Meetings page shows until
/// Close, a new Ask, a quit, or a change of a meeting that it read.
struct MeetingLibraryAnswer {
    enum Content {
        /// No meeting has a final transcript: no model ran.
        case noMeetings
        /// Empty when the meetings do not say.
        case answer(MeetingAnswer)
    }

    let request: MeetingLibraryRequest
    let content: Content
    let read: Set<UUID>
    /// The lines that the model read, as "Speaker: text" by ID: the
    /// tooltips of the cites.
    var lines: [UUID: String] = [:]
}

/// A failed Ask of Ask your meetings.
struct MeetingLibraryFailure {
    let submission: MeetingLibrarySubmission
    let error: MeetingAnswerError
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
        text { "(\($0.time))" }
    }

    /// The answer as text, each cite before its sentence's end mark as
    /// `cite` writes it.
    func text(cite write: (Cite) -> String) -> String {
        sentences.enumerated().map { index, sentence in
            let lead = sentence.lead(first: index == 0, bullet: "- ")
            guard let cite = sentence.cite else { return lead + sentence.text }
            let (words, end) = sentence.parts
            return "\(lead)\(words) \(write(cite))\(end)"
        }
        .joined()
    }
}

extension MeetingAnswer.Sentence {
    /// What goes before the sentence: a space, a line break, or a line break
    /// and `bullet` for a list item.
    func lead(first: Bool, bullet: String) -> String {
        switch start {
        case .sameLine: first ? "" : " "
        case .line: first ? "" : "\n"
        case .item: (first ? "" : "\n") + bullet
        }
    }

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

/// What the page shows of a "Shorter summary".
enum MeetingProposalState {
    case ready(MeetingSummaryProposal)
    /// The summary or the notes changed after it: Ask Again sends the
    /// request again.
    case changed(MeetingAskRequest)
}

/// The summary that "Replace Summary" replaced.
struct MeetingSummaryReplacement: Equatable {
    let id = UUID()
    let meetingID: UUID
    let body: String
    let source: MeetingSummarySource?
    let editedAt: Date?
    /// The body that replaced it.
    let replacement: String
}
