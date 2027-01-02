import Foundation
import SuniyeAnalytics

/// What an Ask read of the transcript.
protocol MeetingAskReading {
    var transcriptDigest: String { get }
    var cutoff: Int? { get }
    /// The end, in samples, of the last line that it read; nil with no line.
    var readThrough: Int? { get }
    /// With a cutoff, the number of lines that it read; nil for the whole
    /// transcript.
    var readCount: Int? { get }
}

extension MeetingAskReading {
    /// The lines that it read differ from the lines at their place in
    /// `segments`. With a cutoff, those are the first `readCount` lines that
    /// end by it: a shown line never moves, and lines show in the order of
    /// their start, so a line that showed after the Ask comes after them,
    /// also when it ends before a line that it read. A line of a failed chunk
    /// that the final pass decodes can come before them: that is a change.
    func readOtherLines(than segments: [MeetingSegment]) -> Bool {
        let lines = MeetingAskSubmission.lines(of: segments, through: cutoff)
        let read = readCount.map { Array(lines.prefix($0)) } ?? lines
        return MeetingTextDigest.transcript(read) != transcriptDigest
    }

    /// It read a line that ends after `cut`.
    func readsPast(_ cut: Int) -> Bool {
        readThrough.map { $0 > cut } ?? false
    }
}

/// One Ask as the app schedules it: the input is fixed when the user asks,
/// and the engine too.
struct MeetingAskSubmission: Identifiable, Sendable, MeetingAskReading {
    let id = UUID()
    let meetingID: UUID
    let request: MeetingAskRequest
    let input: MeetingAskInput
    let engine: MeetingSummaryEngine
    /// What the answer read, so that its page can tell when the text changes.
    let notesDigest: String
    /// The digest of the lines that it read: the lines that end by `cutoff`
    /// when it has one.
    let transcriptDigest: String
    /// For an Ask while the meeting records, the recorded time (audio
    /// samples) that it read up to; nil for the whole transcript.
    let cutoff: Int?
    let readThrough: Int?
    let started = ContinuousClock.now

    var readCount: Int? {
        cutoff == nil ? nil : input.lines.count
    }

    /// `segments`: the transcript as the page shows it; the Ask reads the
    /// lines that end by `cutoff` when it has one.
    init(meetingID: UUID, request: MeetingAskRequest, segments: [MeetingSegment], record: MeetingRecord, notes: String, cutoff: Int?, engine: MeetingSummaryEngine) {
        let read = Self.lines(of: segments, through: cutoff)
        self.init(
            meetingID: meetingID,
            request: request,
            input: MeetingAskInput(segments: read, record: record, notes: notes),
            engine: engine,
            notesDigest: MeetingTextDigest.notes(notes),
            transcriptDigest: MeetingTextDigest.transcript(read),
            cutoff: cutoff,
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
        cutoff: Int?,
        readThrough: Int?
    ) {
        self.meetingID = meetingID
        self.request = request
        self.input = input
        self.engine = engine
        self.notesDigest = notesDigest
        self.transcriptDigest = transcriptDigest
        self.cutoff = cutoff
        self.readThrough = readThrough
    }

    /// The lines of `segments` that end by `cutoff`; all of them with none.
    static func lines(of segments: [MeetingSegment], through cutoff: Int?) -> [MeetingSegment] {
        cutoff.map { cutoff in segments.filter { $0.audioEnd <= cutoff } } ?? segments
    }

    /// The same request and input, asked again, on `engine`.
    func again(on engine: MeetingSummaryEngine) -> MeetingAskSubmission {
        MeetingAskSubmission(
            meetingID: meetingID,
            request: request,
            input: input,
            engine: engine,
            notesDigest: notesDigest,
            transcriptDigest: transcriptDigest,
            cutoff: cutoff,
            readThrough: readThrough
        )
    }
}

/// The last answer of a meeting, as `answer.json` keeps it.
struct MeetingSavedAnswer: Codable, Equatable, Sendable, MeetingAskReading {
    let request: MeetingAskRequest
    let answer: MeetingAnswer
    let engine: MeetingSummaryEngine
    let date: Date
    private(set) var notesDigest: String
    let transcriptDigest: String
    /// The "Them" label that the lines had; nil with no call track.
    let them: String?
    let cutoff: Int?
    let readThrough: Int?
    /// Nil with no cutoff, and in an answer that an older version saved: then
    /// its lines are all the lines that end by `cutoff`.
    let readCount: Int?
    /// The `MeetingFollowUpItems.digest` of the saved summary that the answer
    /// lists the action items of, when no model wrote it. Nil for a model
    /// answer.
    let summaryDigest: String?

    init(_ submission: MeetingAskSubmission, answer: MeetingAnswer, date: Date, summaryDigest: String? = nil) {
        request = submission.request
        self.answer = answer
        engine = submission.engine
        self.date = date
        notesDigest = submission.notesDigest
        transcriptDigest = submission.transcriptDigest
        them = submission.input.speakerLabels?.them
        cutoff = submission.cutoff
        readThrough = submission.readThrough
        readCount = submission.readCount
        self.summaryDigest = summaryDigest
    }

    /// True when the action items of `summary`, as the page holds it, are
    /// not those that the answer lists; false for a model answer. The saved
    /// summary that the answer read has checkboxes for plain list items.
    func summaryChanged(_ summary: String) -> Bool {
        summaryDigest.map { MeetingFollowUpItems(summary: MeetingActionItems.withCheckboxes(summary)).digest != $0 } ?? false
    }

    /// The question that "Ask All Meetings" sends: the answer says that this
    /// meeting does not answer it, with the phrase or in the model's words.
    var questionForAllMeetings: String? {
        guard MeetingAnswerCheck.isRefusal(answer.sentences.map(\.text)), case let .question(question) = request else { return nil }
        return question
    }

    /// What the page shows for an answer with no sentence. An Ask while the
    /// meeting records can come before the first transcript line.
    var emptyText: String {
        if cutoff != nil, readThrough == nil {
            return "Nothing is transcribed yet. Ask again in a moment."
        }
        return answer.isFromPart == true
            ? "No answer found. Suniye read only part of the transcript. Try other words."
            : MeetingAnswerPrompt.notSaid
    }

    /// What changed after the answer. A line that a cite cannot find any
    /// more is a change of the transcript. An answer with a cutoff compares
    /// only the lines that it read, so a line that showed after it is no
    /// change.
    func changes(notes: String, segments: [MeetingSegment], speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryChanges {
        var changes: MeetingSummaryChanges = []
        if MeetingTextDigest.notes(notes) != notesDigest {
            changes.insert(.notes)
        }
        if readOtherLines(than: segments)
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

/// What an Ask ends with: the answer of one meeting, or of Ask your
/// meetings.
enum MeetingAskOutput: Sendable {
    case answer(MeetingAnswerResult)
    case library(MeetingLibraryResult)
}

/// The finished meetings that one library Ask reads. Each scope has its
/// own field, and its Ask, answer and failure show only in its list.
enum MeetingLibraryScope: Hashable, Sendable {
    case all
    /// The meetings with a person, by `MeetingPerson.key`.
    case person(String)
    /// The meetings with a person of a company, by its email domain.
    case company(String)
    case folder(UUID)

    var analytics: MeetingAskScope {
        switch self {
        case .all: .allMeetings
        case .person: .person
        case .company: .company
        case .folder: .folder
        }
    }
}

/// One Ask of Ask your meetings: the question, its scope, the scope's
/// finished meetings when the user asked, and the engine.
struct MeetingLibrarySubmission: Identifiable, Sendable {
    let id = UUID()
    let request: MeetingAskRequest
    let scope: MeetingLibraryScope
    let meetings: [MeetingLibraryMeeting]
    let engine: MeetingSummaryEngine
    let index: MeetingIndex
    /// The saved summaries of the meetings.
    let store: MeetingStore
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

/// The answer of Ask your meetings, which the list of its scope shows
/// until Close, a new Ask, a quit, a change of a meeting that it read, or a
/// change of the scope's finished meetings.
struct MeetingLibraryAnswer {
    enum Content {
        /// No meeting has a final transcript: no model ran.
        case noMeetings
        /// No meeting started in the time that the question names, such as
        /// "last week": no model ran.
        case noMeetingsFrom(String)
        /// Empty when the meetings do not say.
        case answer(MeetingAnswer)
        /// The question asks for a list of open work: the open action items
        /// answer it, and no model ran.
        case openWork(MeetingOpenWorkAsk)
    }

    let request: MeetingAskRequest
    let scope: MeetingLibraryScope
    /// The scope's finished meetings of `source` when the user asked.
    let meetings: Set<UUID>
    var source = MeetingLibrarySource.transcripts
    let content: Content
    let read: Set<UUID>
    /// The lines that the model read, as "Speaker: text" by ID: the
    /// tooltips of the cites.
    var lines: [UUID: String] = [:]
    /// "Covers 20 of 22 meetings."
    var coverage: String?
}

/// The finished meetings of a scope that an Ask of Ask your meetings reads.
/// A change of them ends its read and its answer.
enum MeetingLibrarySource: Equatable {
    /// Those with a transcript.
    case transcripts
    /// Those with a saved summary, also with no transcript.
    case summaries
    /// Those with a transcript or a saved summary.
    case transcriptsAndSummaries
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
        case .searchFailed: "Couldn’t search your meetings."
        case let .failed(failure): failure.cause(hosted: hosted)
        }
    }

    /// The buttons under a failed Ask, the main one first. The same request
    /// fails again when it is too long, so it gets no Try Again.
    func actions(hosted: Bool, canRunOnThisMac: Bool) -> [MeetingSummaryFailureAction] {
        switch self {
        case .questionTooLong, .meetingTooLong: []
        case .searchFailed: [.tryAgain]
        case let .failed(failure): MeetingSummaryFailureAction.actions(for: failure, hosted: hosted, canRunOnThisMac: canRunOnThisMac)
        }
    }
}

extension MeetingAnswer {
    /// The answer as text, each time before its sentence's end mark as
    /// "(00:30)".
    var plainText: String {
        text { "(\($0.target.label))" }
    }

    /// The answer as text, each link before its sentence's end mark as
    /// `link` writes it. A meeting's title keeps its end mark before its link.
    func text(link write: (Link) -> String) -> String {
        zip(sentences, sentences.links).enumerated().map { index, item in
            let (sentence, link) = item
            let lead = sentence.lead(first: index == 0, bullet: "- ", beforeMeeting: "\n\n")
            guard let link else { return lead + sentence.text }
            let (words, end) = sentence.parts
            return "\(lead)\(words) \(write(link))\(end)"
        }
        .joined()
    }

    /// The link behind a sentence.
    struct Link {
        let target: Sentence.Target
        /// The heading above its list, and its line up to the link.
        let context: String
        /// The start of the sentence that the link is behind.
        let start: Sentence.Start
        /// The link shown before it goes to the same meeting, and no sentence
        /// without a link is between them.
        let repeatsMeeting: Bool
    }
}

extension [MeetingAnswer.Sentence] {
    /// The link to show behind each sentence. Sentences next to each other on
    /// one line that have the same link show it once, behind the last one.
    var links: [MeetingAnswer.Link?] {
        var heading = ""
        var line = ""
        var linkedMeeting: UUID?
        return indices.map { index in
            let sentence = self[index]
            if sentence.start == .sameLine {
                line += " " + sentence.text
            } else {
                heading = line.hasSuffix(":") ? line : sentence.start == .item ? heading : ""
                line = sentence.text
            }
            let next = index + 1 < count ? self[index + 1] : nil
            guard let target = sentence.target else {
                linkedMeeting = nil
                return nil
            }
            guard next?.start != .sameLine || next?.target != target else { return nil }
            defer { linkedMeeting = target.meetingID }
            return MeetingAnswer.Link(target: target, context: heading + "\n" + line, start: sentence.start, repeatsMeeting: linkedMeeting == target.meetingID)
        }
    }
}

extension MeetingAnswer.Sentence {
    /// What goes before the sentence: a space, a line break, a line break
    /// and `bullet` for a list item, or `beforeMeeting` for a meeting's title.
    func lead(first: Bool, bullet: String, beforeMeeting: String) -> String {
        switch start {
        case .sameLine: first ? "" : " "
        case .line, .section: first ? "" : "\n"
        case .item: (first ? "" : "\n") + bullet
        case .meeting: first ? "" : beforeMeeting
        }
    }

    /// The words, and the end mark that the time goes before; "" when the
    /// sentence has none. A meeting's title keeps its own end mark.
    var parts: (words: String, end: String) {
        guard start != .meeting, let last = text.last, ".!?".contains(last) else { return (text, "") }
        return (String(text.dropLast()), String(last))
    }
}

extension MeetingAnswer.Cite {
    /// "00:30", as the line showed it.
    var time: String {
        MeetingTranscript.clock(Double(seconds))
    }
}
