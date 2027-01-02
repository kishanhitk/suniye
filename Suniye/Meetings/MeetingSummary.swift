import Foundation
import NaturalLanguage
import SuniyeAnalytics

/// Which model can write a summary now.
enum MeetingSummaryAvailability: Equatable, Sendable {
    case ready(MeetingSummaryEngine)
    /// The local model runs on this Mac once it is downloaded.
    case needsDownload
    /// No on-device model runs on this Mac.
    case unavailable

    /// A hosted model only when `choice` names it: `automatic` never gives
    /// one. A hosted choice is always ready, and a missing key or sign-in is
    /// a failure with its cause, not a wait.
    init(choice: MeetingSummaryModelChoice, apple: AppleFoundationModelsAvailability, localModel: LocalGemmaAvailability) {
        switch choice {
        case .automatic:
            self.init(apple: apple, localModel: localModel)
        case .chatGPT:
            self = .ready(.chatgpt)
        case .apiEndpoint:
            self = .ready(.apiEndpoint)
        }
    }

    /// The local model when it is installed, else Apple Intelligence when it
    /// is ready.
    init(apple: AppleFoundationModelsAvailability, localModel: LocalGemmaAvailability) {
        if localModel.isAvailable {
            self = .ready(.localModel)
        } else if apple.isAvailable {
            self = .ready(.appleIntelligence)
        } else if localModel == .modelNotInstalled {
            self = .needsDownload
        } else {
            self = .unavailable
        }
    }
}

/// One request to a summary model. Single-turn: the model reads
/// `instructions`, a blank line, then `input`.
struct MeetingSummaryRequest: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case summary
        /// Notes or items on part `number` of the `count` parts of a
        /// transcript.
        case part(number: Int, count: Int)
        /// One shorter set of notes from the notes on several parts.
        case join
        /// The items in the user's notes.
        case userNotes
        /// The title and the paragraph, from the joined items.
        case overview
        /// The answer to a question about a meeting.
        case answer
        /// The answer to "What happened last week?": an item for each meeting.
        case recap
        /// Words that the transcript may use for the words of a question.
        case searchWords
        /// The words that name what a question is about.
        case topic
        /// What a question asks for: everything, or one kind of content.
        case wanted
        /// A question in another language, in English.
        case inEnglish
    }

    let kind: Kind
    let instructions: String
    let input: String
    /// The reply has one item on each line.
    var factLines = false

    var maxOutputTokens: Int {
        switch kind {
        case .summary:
            return MeetingSummaryWriter.summaryOutputTokens
        case .overview:
            return MeetingSummaryWriter.overviewOutputTokens
        case .part, .join, .userNotes:
            return MeetingSummaryWriter.partOutputTokens
        case .answer:
            return MeetingAnswerWriter.answerOutputTokens
        case .recap:
            return MeetingLibraryWriter.recapOutputTokens
        case .searchWords:
            return MeetingAnswerWriter.searchWordsOutputTokens
        case .topic:
            return MeetingLibraryWriter.topicOutputTokens
        case .wanted:
            return MeetingLibraryWriter.wantedOutputTokens
        case .inEnglish:
            return MeetingForeignTime.outputTokens
        }
    }

    var text: String {
        instructions + "\n\n" + input
    }
}

extension MeetingSummaryEngine {
    /// The meeting text stays on the Mac.
    var isOnDevice: Bool {
        switch self {
        case .localModel, .appleIntelligence:
            return true
        case .apiEndpoint, .chatgpt:
            return false
        }
    }
}

/// One model, as the summary writer uses it.
protocol MeetingSummaryModel {
    /// The model reads the whole transcript in one request when it fits.
    /// False for a small model, which finds more in short parts.
    var readsWholeTranscript: Bool { get }
    /// The model adds facts beside the question to an answer. An Ask then
    /// wants one sentence about one fact. With this rule, the local model
    /// refuses questions that the meeting answers.
    var addsToAnswers: Bool { get }
    /// An Ask gives the user a name. Without one, the local model mixes up
    /// the user with the other people of a call. Apple's model answers worse
    /// with it.
    var namesUser: Bool { get }
    /// For an English part, the model gets the items as one fact on each
    /// line, at most 10 lines in all. A small model then keeps more facts of
    /// a long meeting. Apple's model repeats items and gives more tasks to
    /// the wrong person with it.
    var listsFactsByLine: Bool { get }
    /// In a list of several meetings, the model writes facts of one meeting
    /// under another and gives tasks to the wrong person. A plain recap of a
    /// few meetings then comes from their saved summaries when these hold it,
    /// and that of many asks the model about a few at a time. An English
    /// question with "yesterday" or "last week" about the only meeting of this
    /// time keeps these words: without them, the answer is longer, and more of
    /// it is wrong.
    var mixesUpMeetings: Bool { get }
    /// The model sees from example questions what a question wants. A larger
    /// model follows a rule in words better.
    var learnsFromExamples: Bool { get }
    /// Tokens that one request holds: the prompt and the answer together.
    func contextTokens() async -> Int
    /// Tokens in `text` by the model's own tokenizer, or nil when the model
    /// cannot count.
    func tokenCount(_ text: String) async -> Int?
    /// Throws `LLMPostProcessorError.outputTruncated` when the answer did not
    /// fit. The Apple model cannot tell: it cuts an answer at the output limit
    /// with no error. For a `.part` reply that the limit cut, the local model
    /// throws `MeetingSummaryCutReply` with the complete items.
    /// A hosted model throws `MeetingSummaryError.failed` with the kind.
    func generate(_ request: MeetingSummaryRequest) async throws -> String
}

extension MeetingSummaryModel {
    /// The model's reply, or `MeetingSummaryError.failed` with the kind of
    /// the failure. A reply that comes after a cancel is dropped.
    func reply(to request: MeetingSummaryRequest) async throws -> String {
        try Task.checkCancellation()
        let reply: String
        do {
            reply = try await generate(request)
        } catch {
            // A cancel surfaces as different errors (a stopped server start,
            // an Apple model error); the task's state tells it from a failure.
            if Task.isCancelled {
                throw CancellationError()
            }
            if let failure = error as? MeetingSummaryError {
                throw failure
            }
            if let cut = error as? MeetingSummaryCutReply {
                AppLogger.shared.log(.info, "meeting summary reply cut kind=\(request.kind)")
                throw cut
            }
            // Only the domain and the code: app.log goes into diagnostic
            // reports, and an error description can hold meeting text.
            let underlying = error as NSError
            AppLogger.shared.log(.error, "meeting summary request failed kind=\(request.kind) domain=\(underlying.domain) code=\(underlying.code)")
            throw MeetingSummaryError.failed(MeetingSummaryWriter.failure(of: error))
        }
        try Task.checkCancellation()
        return reply
    }

    /// The model's own count, else an estimate. A count that a cancel
    /// stopped is not an estimate.
    func tokens(in text: String) async throws -> Int {
        let counted = await tokenCount(text)
        try Task.checkCancellation()
        return counted ?? (text.count + MeetingSummaryWriter.charactersPerToken - 1) / MeetingSummaryWriter.charactersPerToken
    }
}

struct MeetingSummaryInput: Sendable {
    let segments: [MeetingSegment]
    /// The user's notes as plain lines: a model copies Markdown marks into
    /// the summary.
    let notes: String
    /// Each line of the notes that the summary keeps word for word: the
    /// headings of the notes are not lines of the summary.
    let noteLines: [String]
    let template: MeetingTemplate
    /// False when the meeting had no call track, so no line has a speaker.
    let speakerLabels: MeetingSpeakerLabels?

    init(segments: [MeetingSegment], notes: String, template: MeetingTemplate, speakerLabels: MeetingSpeakerLabels?) {
        self.segments = segments
        self.notes = Self.plainNotes(notes)
        noteLines = MarkdownPlainText.lines(of: notes, headings: false)
        self.template = template
        self.speakerLabels = speakerLabels
    }

    static func plainNotes(_ markdown: String) -> String {
        MarkdownPlainText.lines(of: markdown, headings: true).joined(separator: "\n")
    }
}

struct MeetingSummary: Equatable, Sendable {
    let title: String?
    /// Markdown: "## " headings, "- " list lines and plain lines.
    let body: String
    /// The transcript parts that got notes of their own; 1 when the
    /// transcript fit in one request.
    let parts: Int
}

enum MeetingSummaryError: Error, Equatable {
    /// Fewer than `MeetingSummaryWriter.minimumWords` words and no notes.
    case tooLittleSpeech
    case failed(MeetingSummaryFailure)
}

/// A part reply that the output limit cut, without its incomplete last item.
struct MeetingSummaryCutReply: Error {
    let text: String

    /// The text of `reply` to `request` before the end of its last complete
    /// item, nil when it has none. A line break ends an item, and so does a
    /// ";" when the request has no fact lines. Read before any trim: a reply
    /// cut right after a line break keeps its last line.
    static func complete(_ reply: String, of request: MeetingSummaryRequest) -> String? {
        reply.lastIndex { $0.isNewline || (!request.factLines && $0 == ";") }.map { String(reply[..<$0]) }
    }
}

extension MeetingSummaryFailure {
    /// The cause that the meeting page shows. `hosted`: a service ran the
    /// summary, not this Mac.
    func cause(hosted: Bool) -> String {
        switch self {
        case .truncated:
            return "The model stopped before it finished."
        case .timeout:
            return hosted ? "The summary service took too long." : "The model took too long."
        case .network:
            return "No connection to the summary service."
        case .keyRejected:
            return "The API key was rejected."
        case .serviceError:
            return "The summary service returned an error."
        case .notSetUp:
            return "The summary model is not set up."
        case .signInEnded:
            return "Connect ChatGPT again."
        case .planLimit:
            return "Your ChatGPT plan limit is reached."
        case .planNotAllowed:
            return "This ChatGPT account cannot use its plan in Suniye."
        case .notReady:
            return "The model is not ready."
        case .empty:
            return "The model wrote nothing."
        case .modelError:
            return "The model stopped with an error."
        case .transcriptUnreadable:
            return MeetingStore.StoreError.unreadableTranscript.localizedDescription
        case .notesUnreadable:
            return "Suniye can’t read the notes."
        }
    }
}

/// A button under a failed summary or Ask.
enum MeetingSummaryFailureAction: Equatable {
    case tryAgain
    case meetingSettings
    /// Runs the same work on an on-device model.
    case onThisMac
    /// Opens the usage page of ChatGPT settings.
    case manageUsage

    /// The main one first. A failure that only a change in Settings can end
    /// gets no Try Again. After a hosted run, an on-device model can do the
    /// work once.
    static func actions(for failure: MeetingSummaryFailure?, hosted: Bool, canRunOnThisMac: Bool) -> [MeetingSummaryFailureAction] {
        var actions: [MeetingSummaryFailureAction]
        switch failure {
        case .transcriptUnreadable, .notesUnreadable:
            return [.tryAgain]
        case .keyRejected, .notSetUp, .signInEnded, .planNotAllowed:
            actions = [.meetingSettings]
        case .planLimit:
            actions = [.manageUsage, .tryAgain]
        case .timeout, .truncated, .empty, .notReady, .modelError, .network, .serviceError, nil:
            actions = [.tryAgain]
        }
        if hosted, canRunOnThisMac {
            actions.append(.onThisMac)
        }
        return actions
    }
}

extension MeetingRecord {
    /// A service ran the last summary, not this Mac.
    var summaryRanOnService: Bool {
        summaryEngine?.isOnDevice == false
    }

    /// The buttons under a failed summary, the main one first.
    func summaryFailureActions(canSummarizeOnThisMac: Bool) -> [MeetingSummaryFailureAction] {
        MeetingSummaryFailureAction.actions(for: summaryFailure, hosted: summaryRanOnService, canRunOnThisMac: canSummarizeOnThisMac)
    }
}

/// Writes a meeting's summary with one model.
///
/// For a template with list sections (`MeetingSummaryLayout`), the transcript
/// is cut into parts at segment edges, and each part, and the user's notes,
/// give their items under those sections. Code joins the items in meeting
/// order and drops repeats, so no last step can lose an item; the model then
/// writes only the title and the paragraph. A template with no list section
/// is written by the model from the whole transcript, or from notes on its
/// parts when it does not fit. An open question of a small model stays only
/// when a transcript sentence asks it.
///
/// The answer to each request is kept: a summary that a dictation stopped
/// goes on where it stopped.
actor MeetingSummaryWriter {
    static let minimumWords = 25
    static let summaryOutputTokens = 1_200
    static let partOutputTokens = 500
    static let overviewOutputTokens = 300
    /// A small model keeps more items from a shorter part, so a part stays
    /// under this size also when the context could hold more.
    static let maximumPartTokens = 4_000
    /// A long template leaves less room for the transcript in each part.
    /// Below this room, a long meeting would need hundreds of requests, so
    /// the model writes the summary from the whole transcript.
    static let minimumPartTokens = 1_000
    /// The share of the context that a prompt may fill: the rest is for the
    /// chat template's own tokens and a count that is a little low.
    static let fillFactor = 0.9
    /// For a model that cannot count its tokens.
    static let charactersPerToken = 2
    /// The context that a hosted model is planned with. The real one can be
    /// larger; about 4 hours of talk fit in this one.
    static let hostedContextTokens = 128_000

    private let model: MeetingSummaryModel
    private var answers: [MeetingSummaryRequest: Answer] = [:]

    /// A reply of the model. `isCut`: the output limit cut it, and `text`
    /// holds only its complete items.
    private struct Answer {
        let text: String
        let isCut: Bool
    }

    init(model: MeetingSummaryModel) {
        self.model = model
    }

    /// A summary needs `minimumWords` spoken words, or notes.
    static func hasEnoughSpeech(_ segments: [MeetingSegment], notes: String) -> Bool {
        MeetingTranscript.wordCount(of: segments) >= minimumWords || !isBlank(notes)
    }

    static func isBlank(_ notes: String) -> Bool {
        notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func write(_ input: MeetingSummaryInput) async throws -> MeetingSummary {
        guard Self.hasEnoughSpeech(input.segments, notes: input.notes) else {
            throw MeetingSummaryError.tooLittleSpeech
        }
        let summary: MeetingSummary
        if !model.readsWholeTranscript,
           let layout = MeetingSummaryLayout(template: input.template),
           let bySection = try await writeBySection(input, layout: layout) {
            summary = bySection
        } else {
            summary = try await writeWhole(input)
        }
        return MeetingPronouns.summary(summary, of: input)
    }

    // MARK: - By section

    /// Nil when the template leaves too little room for a part, or when
    /// neither the notes nor the transcript give an item: the model then
    /// writes the summary from the transcript.
    private func writeBySection(_ input: MeetingSummaryInput, layout: MeetingSummaryLayout) async throws -> MeetingSummary? {
        let context = await model.contextTokens()
        // The request with fact lines is the longer one, so its room fits both.
        let empty = MeetingSummaryPrompt.items(transcript: "", number: 1, of: 1, template: input.template, sections: layout.lists, speakerLabels: input.speakerLabels, factLines: model.listsFactsByLine)
        let room = min(budget(context: context, output: Self.partOutputTokens), Self.maximumPartTokens) - (try await tokens(in: empty.text))
        guard room >= Self.minimumPartTokens else { return nil }
        let parts = try await split(input, room: room)

        // The user's lines come first in each section, so a repeat of one of
        // them from the transcript goes. A line that fits no section goes
        // under "Notes". The model sorts the headings of the notes too, as
        // context, and they stay out of the summary.
        let notesSection = layout.lists.first { $0.lowercased() == MeetingSummaryLayout.notesSection.lowercased() } ?? MeetingSummaryLayout.notesSection
        let kept = Set(input.noteLines)
        let notes = try await sort(input.notes.isEmpty ? [] : input.notes.components(separatedBy: "\n"), template: input.template, sections: layout.lists, unplaced: notesSection, context: context)
            .compactMapValues { lines in
                let own = lines.filter(kept.contains)
                return own.isEmpty ? nil : own
            }
        var sections = layout.sections
        if notes[notesSection] != nil, !sections.contains(notesSection) {
            sections.append(notesSection)
        }
        let lists = sections.filter { $0 != layout.paragraph }
        let questions = layout.lists.first(where: MeetingSummaryLayout.isOpenQuestions)
        let matcher = questions.map { _ in MeetingSummaryItems.questionMatcher(input.segments) }
        // A model can copy the name of its part from the request, alone or
        // before ":" at the start of an item.
        let partLabels = Set(parts.indices.map { MeetingSummaryPrompt.partLabel($0 + 1, of: parts.count) })
        let withoutPartLabel = { (item: String, section: String) -> String? in
            let label = item.components(separatedBy: ":")[0]
            guard partLabels.contains(label) else { return item }
            let fact = String(item.dropFirst(label.count)).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            return MeetingSummaryText.namesOnlyTheRequest(fact) || MeetingSummaryText.saysNothing(fact, about: section) ? nil : fact
        }
        var found = [notes]
        for (index, part) in parts.enumerated() {
            let transcript = MeetingTranscript.turns(part, timeline: nil, speakerLabels: input.speakerLabels).joined(separator: "\n")
            let request = MeetingSummaryPrompt.items(transcript: transcript, number: index + 1, of: parts.count, template: input.template, sections: layout.lists, speakerLabels: input.speakerLabels, factLines: model.listsFactsByLine && Self.isEnglish(part))
            let reply = try await answer(to: request)
            var items: [String: [String]] = [:]
            for (section, list) in MeetingSummaryItems.parse(reply.text, sections: layout.lists) {
                items[section] = list.compactMap { withoutPartLabel($0, section) }
            }
            if let questions, let matcher {
                items[questions] = items[questions]?.filter { MeetingSummaryItems.isAsked($0, by: matcher) }
            }
            // Without an item, a cut reply would drop the part with no sign.
            guard !reply.isCut || items.values.contains(where: { !$0.isEmpty }) else {
                throw MeetingSummaryError.failed(.truncated)
            }
            found.append(items)
        }
        let items = MeetingSummaryItems.join(found, sections: lists)
        guard items.values.contains(where: { !$0.isEmpty }) else { return nil }
        let overview = try await overview(of: items, sections: lists, layout: layout, context: context)
        var blocks: [String] = []
        for section in sections {
            if section == layout.paragraph {
                if !overview.paragraph.isEmpty {
                    blocks.append("## \(section)\n\(overview.paragraph)")
                }
            } else if let list = items[section], !list.isEmpty {
                blocks.append((["## \(section)"] + list.map { "- \($0)" }).joined(separator: "\n"))
            }
        }
        return MeetingSummary(title: overview.title, body: blocks.joined(separator: "\n\n"), parts: parts.count)
    }

    /// The lines of the notes under the sections that the model gives them,
    /// word for word and in the order of the notes. An item of the answer, or
    /// a run of items, places the first open line with the same words: the
    /// model splits a line with a ";" into two items. A line that no item
    /// places goes under `unplaced`.
    private func sort(_ lines: [String], template: MeetingTemplate, sections: [String], unplaced: String, context: Int) async throws -> [String: [String]] {
        guard !lines.isEmpty else { return [:] }
        let empty = MeetingSummaryPrompt.items(notes: "", template: template, sections: sections)
        let room = min(budget(context: context, output: Self.partOutputTokens), Self.maximumPartTokens) - (try await tokens(in: empty.text))
        let words = lines.map(MeetingTranscript.words(in:))
        let longest = words.map(\.count).max() ?? 0
        var placed: [Int: String] = [:]
        for piece in try await split(notes: lines, room: room) {
            let request = MeetingSummaryPrompt.items(notes: piece.joined(separator: "\n"), template: template, sections: sections)
            let answer = MeetingSummaryItems.parse(try await run(request), sections: sections)
            for section in sections {
                let items = (answer[section] ?? []).map(MeetingTranscript.words(in:))
                var start = items.startIndex
                while start < items.endIndex {
                    var run: [String] = []
                    var next = start + 1
                    for end in start ..< items.endIndex {
                        run += items[end]
                        guard run.count <= longest else { break }
                        if !run.isEmpty, let index = words.indices.first(where: { placed[$0] == nil && words[$0] == run }) {
                            placed[index] = section
                            next = end + 1
                            break
                        }
                    }
                    start = next
                }
            }
        }
        var sorted: [String: [String]] = [:]
        for (index, line) in lines.enumerated() {
            sorted[placed[index] ?? unplaced, default: []].append(line)
        }
        return sorted
    }

    /// The title, and the paragraph when the template has one, from the
    /// joined items. When they do not all fit, each section gives its first
    /// items; when one item of each section does not fit either, or the
    /// request fails, the summary has no title and no paragraph.
    private func overview(
        of items: [String: [String]],
        sections: [String],
        layout: MeetingSummaryLayout,
        context: Int
    ) async throws -> (title: String?, paragraph: String) {
        let room = budget(context: context, output: Self.overviewOutputTokens)
        var shown = items
        var request = MeetingSummaryPrompt.overview(items: shown, sections: sections, layout: layout)
        while try await tokens(in: request.text) > room, let longest = shown.values.map(\.count).max(), longest > 1 {
            shown = shown.mapValues { Array($0.prefix(max(1, $0.count / 2))) }
            request = MeetingSummaryPrompt.overview(items: shown, sections: sections, layout: layout)
        }
        guard try await tokens(in: request.text) <= room else { return (nil, "") }
        do {
            return MeetingSummaryText.overview(try await run(request), heading: layout.paragraph)
        } catch MeetingSummaryError.failed {
            return (nil, "")
        }
    }

    // MARK: - Whole

    private func writeWhole(_ input: MeetingSummaryInput) async throws -> MeetingSummary {
        let notes = input.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = await model.contextTokens()
        let summaryBudget = budget(context: context, output: Self.summaryOutputTokens)
        let transcript = MeetingTranscript.turns(input.segments, timeline: nil, speakerLabels: input.speakerLabels)
        let whole = MeetingSummaryPrompt.summary(
            template: input.template,
            notes: notes,
            transcript: transcript.joined(separator: "\n"),
            speakerLabels: input.speakerLabels
        )
        let answer: String
        var parts = 1
        if try await tokens(in: whole.text) <= summaryBudget {
            answer = try await run(whole)
        } else {
            var partNotes = try await notesOnParts(input, context: context)
            parts = partNotes.count
            while true {
                let combine = MeetingSummaryPrompt.summary(
                    template: input.template,
                    notes: notes,
                    partNotes: partNotes,
                    speakerLabels: input.speakerLabels
                )
                var fits = partNotes.count == 1
                if !fits {
                    fits = try await tokens(in: combine.text) <= summaryBudget
                }
                if fits {
                    answer = try await run(combine)
                    break
                }
                partNotes = try await joinInGroups(partNotes, context: context)
            }
        }
        let parsed = MeetingSummaryText.parse(answer)
        guard !parsed.body.isEmpty else {
            throw MeetingSummaryError.failed(.empty)
        }
        var body = MeetingSummaryText.keeping(input.noteLines, in: parsed.body)
        if !model.readsWholeTranscript {
            body = MeetingSummaryText.askedQuestions(in: body, notes: Set(input.noteLines), segments: input.segments)
        }
        guard !body.isEmpty else {
            throw MeetingSummaryError.failed(.empty)
        }
        return MeetingSummary(title: parsed.title, body: body, parts: parts)
    }

    private func notesOnParts(_ input: MeetingSummaryInput, context: Int) async throws -> [String] {
        let empty = MeetingSummaryPrompt.part(transcript: "", number: 1, of: 1, speakerLabels: input.speakerLabels)
        let room = budget(context: context, output: Self.partOutputTokens) - (try await tokens(in: empty.text))
        let parts = try await split(input, room: room)
        var notes: [String] = []
        for (index, part) in parts.enumerated() {
            let transcript = MeetingTranscript.turns(part, timeline: nil, speakerLabels: input.speakerLabels).joined(separator: "\n")
            let request = MeetingSummaryPrompt.part(transcript: transcript, number: index + 1, of: parts.count, speakerLabels: input.speakerLabels)
            notes.append(try await run(request))
        }
        return notes
    }

    /// Joins notes in groups of two or more, so each round has fewer notes.
    private func joinInGroups(_ notes: [String], context: Int) async throws -> [String] {
        let room = budget(context: context, output: Self.partOutputTokens)
        var groups: [[String]] = []
        var current: [String] = []
        for note in notes {
            if current.count >= 2, try await tokens(in: MeetingSummaryPrompt.join(current + [note]).text) > room {
                groups.append(current)
                current = []
            }
            current.append(note)
        }
        groups.append(current)
        var joined: [String] = []
        for group in groups {
            joined.append(group.count == 1 ? group[0] : try await run(MeetingSummaryPrompt.join(group)))
        }
        return joined
    }

    // MARK: - Parts

    /// Cuts the transcript at segment edges into parts of at most `room`
    /// tokens.
    private func split(_ input: MeetingSummaryInput, room: Int) async throws -> [[MeetingSegment]] {
        let segments = MeetingTranscript.ordered(input.segments)
        let fullText = MeetingTranscript.turns(segments, timeline: nil, speakerLabels: input.speakerLabels).joined(separator: "\n")
        let tokensPerCharacter = Double(try await tokens(in: fullText)) / Double(max(1, fullText.count))
        // A segment costs its text, a speaker label with ": ", and a line break.
        let callLabel = max(MeetingTrack.allCases.map(\.speakerLabel.count).max() ?? 0, input.speakerLabels?.them?.count ?? 0)
        return Self.pack(segments, room: room) { segment in
            let label = input.speakerLabels == .named ? MeetingSpeakerLabels.named.label(segment).count : callLabel
            return Double(segment.text.count + label + 3) * tokensPerCharacter
        }
    }

    /// Cuts the lines of the user's notes into pieces of at most `room`
    /// tokens.
    private func split(notes lines: [String], room: Int) async throws -> [[String]] {
        let text = lines.joined(separator: "\n")
        let tokensPerCharacter = Double(try await tokens(in: text)) / Double(max(1, text.count))
        return Self.pack(lines, room: room) { Double($0.count + 1) * tokensPerCharacter }
    }

    /// Fills each group up to `room`, in order; an element that is larger
    /// than `room` is a group of its own.
    private static func pack<Element>(_ elements: [Element], room: Int, cost: (Element) -> Double) -> [[Element]] {
        var groups: [[Element]] = []
        var current: [Element] = []
        var used = 0.0
        for element in elements {
            let size = cost(element)
            if !current.isEmpty, used + size > Double(room) {
                groups.append(current)
                current = []
                used = 0
            }
            current.append(element)
            used += size
        }
        if !current.isEmpty {
            groups.append(current)
        }
        return groups
    }

    /// With fact lines, the local model writes the facts of a part in
    /// another language in English.
    private static func isEnglish(_ segments: [MeetingSegment]) -> Bool {
        NLLanguageRecognizer.dominantLanguage(for: segments.map(\.text).joined(separator: "\n")) == .english
    }

    // MARK: - Requests

    /// Fails with `.truncated` when the output limit cut the reply.
    private func run(_ request: MeetingSummaryRequest) async throws -> String {
        let reply = try await answer(to: request)
        guard !reply.isCut else {
            throw MeetingSummaryError.failed(.truncated)
        }
        return reply.text
    }

    private func answer(to request: MeetingSummaryRequest) async throws -> Answer {
        try Task.checkCancellation()
        if let answer = answers[request] {
            return answer
        }
        let answer: Answer
        do {
            answer = Answer(text: try await model.reply(to: request), isCut: false)
        } catch let cut as MeetingSummaryCutReply {
            answer = Answer(text: cut.text, isCut: true)
        }
        answers[request] = answer
        return answer
    }

    private func tokens(in text: String) async throws -> Int {
        try await model.tokens(in: text)
    }

    private func budget(context: Int, output: Int) -> Int {
        Self.budget(context: context, output: output)
    }

    static func budget(context: Int, output: Int) -> Int {
        Int(Double(context - output) * fillFactor)
    }

    static func failure(of error: Error) -> MeetingSummaryFailure {
        switch error as? LLMPostProcessorError {
        case .outputTruncated:
            return .truncated
        case .timeout:
            return .timeout
        case .invalidConfiguration:
            return .notReady
        case .emptyOutput, .malformedResponse:
            return .empty
        case .provider, .network, .unauthorized, .none:
            return .modelError
        }
    }
}

/// The requests to the model. A small model follows the rules it read last,
/// so each request puts the transcript or the notes first and the rules
/// after them.
enum MeetingSummaryPrompt {
    static func summary(template: MeetingTemplate, notes: String, transcript: String, speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .summary,
            instructions: "You write the summary of a meeting from its transcript.",
            input: "<transcript>\n\(transcript)\n</transcript>\n\n" + notesBlock(notes) + "\n\n" + summaryRules(template: template, speakerLabels: speakerLabels)
        )
    }

    static func summary(template: MeetingTemplate, notes: String, partNotes: [String], speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .summary,
            instructions: "You write the summary of a meeting from notes on the parts of its transcript.",
            input: partNotesBlock(partNotes) + "\n\n" + notesBlock(notes) + "\n\n" + summaryRules(template: template, speakerLabels: speakerLabels)
        )
    }

    /// The start of the rules of a part, join and notes request. A small
    /// model can write them again after its answer.
    static let rulesStart = "Rules:\n" + noteItemRule

    /// The start of the rules of a part request with one fact on each line.
    static let factRulesStart = "Rules:\n" + factLineRule

    static func part(transcript: String, number: Int, of count: Int, speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .part(number: number, count: count),
            instructions: "You take notes on one part of a long meeting.",
            input: """
            <transcript part="\(partLabel(number, of: count))">
            \(transcript)
            </transcript>

            Fill in these four lines from this part of the meeting:
            \(noteLines)

            \(rulesStart)
            - Write each item in your own short words. Do not copy lines of the transcript.
            - Keep names, numbers and dates as the transcript says them.
            - For a task, say who does it and by when.
            - Leave out opinions and talk that decides nothing.
            \(speakerRule(speakerLabels))
            - Write in the language of the transcript.
            """
        )
    }

    static func join(_ notes: [String]) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .join,
            instructions: "You join notes on the parts of a meeting.",
            input: partNotesBlock(notes) + """


            Join these notes into the same four lines:
            \(noteLines)

            \(rulesStart)
            - Keep every decision, every task with who does it, every date and number, and every open question.
            - Remove repeats.
            - Write in the language of the notes.
            """
        )
    }

    /// The name of a part in its request.
    static func partLabel(_ number: Int, of count: Int) -> String {
        "\(number) of \(count)"
    }

    /// The items of one part under the template's list sections. With
    /// `factLines`, each item is a line of its own after its label.
    static func items(transcript: String, number: Int, of count: Int, template: MeetingTemplate, sections: [String], speakerLabels: MeetingSpeakerLabels?, factLines: Bool) -> MeetingSummaryRequest {
        let form = factLines ? [factLineRule, labelRule, onlyLinesRule, factLimitRule] : [noteItemRule, labelRule, onlyLinesRule, itemLimitRule]
        let rules = form
            + sections.compactMap { sectionRules[$0] }
            + [
                "- Write each item in your own short words. Do not copy lines of the transcript.",
                "- Keep names, numbers and dates as the transcript says them.",
                "- Leave out talk with no result, such as an update with no change, \"we will see\" or \"no news yet\".",
                speakerRule(speakerLabels),
            ]
            + (factLines ? [ownerRule] : [])
            + ["- Write in the language of the transcript."]
        let task = factLines ? "Write the facts of this part of the meeting, each on its own line after one of these labels:" : "Fill in these lines from this part of the meeting:"
        return MeetingSummaryRequest(
            kind: .part(number: number, count: count),
            instructions: "You take notes on one part of a meeting.",
            input: """
            <transcript part="\(partLabel(number, of: count))">
            \(transcript)
            </transcript>

            \(templateGuide(template))\(task)
            \(labels(sections))

            Rules:
            \(rules.joined(separator: "\n"))
            """,
            factLines: factLines
        )
    }

    /// The items of the user's notes under the template's list sections.
    static func items(notes: String, template: MeetingTemplate, sections: [String]) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .userNotes,
            instructions: "You sort the notes that a user took in a meeting.",
            input: """
            \(notesBlock(notes))

            \(templateGuide(template))Fill in these lines from the notes:
            \(labels(sections))

            \(rulesStart)
            \(labelRule)
            \(onlyLinesRule)
            - Keep the user's words.
            - Write in the language of the notes.
            """
        )
    }

    /// The title line and, when the layout has one, the paragraph of the
    /// summary. Of the template, the request holds only the paragraph guide:
    /// with the whole template, a model writes the whole summary.
    static func overview(items: [String: [String]], sections: [String], layout: MeetingSummaryLayout) -> MeetingSummaryRequest {
        let notes = sections.compactMap { section in
            items[section].flatMap { $0.isEmpty ? nil : "\(section): \($0.joined(separator: "; "))" }
        }
        let task = layout.paragraph.map { name in
            (["- Then write the \"\(name)\" section as one paragraph of at most 60 words. Stop after it."] + layout.paragraphGuide.map { "- \($0)" })
                .joined(separator: "\n")
        } ?? "- Write only the title line."
        return MeetingSummaryRequest(
            kind: .overview,
            instructions: "You write the title of a meeting from notes on it.",
            input: """
            <meeting_notes>
            \(notes.joined(separator: "\n"))
            </meeting_notes>

            Rules:
            - Start with one line: "Title: " and a short title for the meeting, at most 8 words.
            \(task)
            - Use only facts from the notes. Do not guess.
            - Write plain text: no lists, no headings, and no copy of the notes.
            - Write in the language of the notes.
            """
        )
    }

    private static let datesAndNumbers = "Dates and numbers"

    private static func labels(_ sections: [String]) -> String {
        sections.map { "\($0):" }.joined(separator: "\n")
    }

    private static func templateBlock(_ template: MeetingTemplate) -> String {
        "<template>\n\(template.sections)\n</template>"
    }

    /// A template that the user wrote or edited, as a guide to its sections.
    /// The built-in sections have rules here instead: with the template text,
    /// models wrote a whole summary into each part answer.
    private static func templateGuide(_ template: MeetingTemplate) -> String {
        guard !MeetingTemplate.builtIn.contains(template) else { return "" }
        return "The user's template says what each section holds. Do not write the summary.\n" + templateBlock(template) + "\n\n"
    }

    /// What goes under the sections of the built-in templates. A model put
    /// remarks such as "the menu is hard to find" under every label.
    private static let sectionRules = [
        "Decisions": "- Under \"Decisions\", put only what the people agreed to do, or agreed not to do.",
        "Action items": "- Under \"Action items\", put only work that a person said they will do, with who does it and by when.",
        "Open questions": "- Under \"Open questions\", put only a question that someone asked and nobody answered.",
        datesAndNumbers: "- Put a date or a number with the item it belongs to. Under \"\(datesAndNumbers)\", put each one that fits no other line, with what it is about.",
    ]

    private static func summaryRules(template: MeetingTemplate, speakerLabels: MeetingSpeakerLabels?) -> String {
        """
        <template>
        \(template.sections)
        </template>

        Write the summary of the meeting above.

        Rules:
        - Start with one line: "Title: " and a short title for the meeting, at most 8 words.
        - Then write the sections of the template, in its order, each under its "## " heading.
        - Keep every decision, every task with who does it, and every date and number that someone gave.
        - Write each list item as one line that starts with "- ". Write plain text: no bold, no tables.
        - Leave out a section that has nothing to put in it.
        - Use only facts from the meeting. Do not guess.
        \(speakerRule(speakerLabels))
        - Copy each line of the notes word for word, as one list line, into the section where it fits. Do not write it again in other words.
        - When the user's notes and the meeting disagree, follow the notes.
        - Write in the language of the meeting.
        """
    }

    /// The lines of part notes: the part and the join prompts ask for the
    /// same ones.
    private static let noteLines = """
        Decisions:
        Tasks:
        Dates and numbers:
        Open questions:
        """
    private static let noteItemRule = "- After each label, write the items on the same line, separated by \"; \". Write \"none\" when there is none."
    private static let labelRule = "- Copy each label exactly as it is written above, also when you write the items in another language."
    private static let onlyLinesRule = "- Write only these lines: no other section, no heading and no text before or after them."
    private static let itemLimitRule = "- Write at most 3 items after each label: the ones that matter most."
    private static let factLineRule = "- Write each fact as one line that starts with its label, then the fact. A label can start many lines."
    private static let factLimitRule = "- Write at most 10 lines, the facts that matter most first."
    private static let ownerRule = "- Give a task to the person who said they will do it, or who agreed to do it when asked. A person who asks for the work, or who gives it to someone, does not own it."

    static func speakerRule(_ speakerLabels: MeetingSpeakerLabels?) -> String {
        switch speakerLabels {
        case nil:
            return "- The transcript does not say who speaks."
        case .named:
            return "- A speaker label says who spoke, when it is known. \"\(MeetingSpeakerLabels.unknownSpeaker)\" means unknown. Do not assume which speaker is the user."
        case let .call(them):
            let you = "- \"\(MeetingTrack.you.speakerLabel)\" is the user."
            guard them != MeetingTrack.them.speakerLabel else {
                return "\(you) \"\(MeetingTrack.them.speakerLabel)\" is the other people on the call."
            }
            return "\(you) \"\(them)\" is the other person on the call."
        }
    }

    private static func notesBlock(_ notes: String) -> String {
        "<notes>\n\(notes.isEmpty ? "(none)" : notes)\n</notes>"
    }

    private static func partNotesBlock(_ notes: [String]) -> String {
        let parts = notes.enumerated().map { "Part \($0.offset + 1):\n\($0.element)" }
        return "<part_notes>\n\(parts.joined(separator: "\n\n"))\n</part_notes>"
    }
}

/// The sections of a template that code can read: its "## " headings, in
/// order. A section named Overview or Summary is the paragraph that the model
/// writes last; every other section is a list that code joins from the notes
/// on the parts.
struct MeetingSummaryLayout: Equatable, Sendable {
    let sections: [String]
    let paragraph: String?
    /// The template lines between the paragraph heading and the next
    /// heading, but not "Under <another heading>," lines, then the lines that
    /// start with "Under", the paragraph name and a comma, such as "Under
    /// Overview, write two or three sentences". After the last heading, the
    /// lines are about the whole summary.
    let paragraphGuide: [String]

    static let paragraphNames = ["overview", "summary"]
    /// The section of the lines of the notes that fit no other section.
    static let notesSection = "Notes"
    static let openQuestions = "Open questions"

    /// Also "Open questions:", as a model writes a heading.
    static func isOpenQuestions(_ section: String) -> Bool {
        [openQuestions.lowercased(), openQuestions.lowercased() + ":"].contains(section.lowercased())
    }

    var lists: [String] {
        sections.filter { $0 != paragraph }
    }

    /// Nil for a template with no list section, or with two sections of one
    /// name: code reads the items by section name.
    init?(template: MeetingTemplate) {
        let lines = template.sections.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let headings = lines.compactMap(Self.heading)
        let paragraph = headings.first { Self.paragraphNames.contains($0.lowercased()) }
        guard headings.contains(where: { $0 != paragraph }),
              Set(headings.map { $0.lowercased() }).count == headings.count
        else { return nil }
        sections = headings
        self.paragraph = paragraph
        paragraphGuide = paragraph.map { name in
            let others = headings.filter { $0 != name }
            let after = lines.drop { Self.heading($0) != name }.dropFirst()
            let block = after.prefix { Self.heading($0) == nil }
            let underHeading = block.count < after.count
                ? block.filter { line in !line.isEmpty && !others.contains { Self.isGuide(line, for: $0) } }
                : []
            return underHeading + lines.filter { Self.isGuide($0, for: name) && !underHeading.contains($0) }
        } ?? []
    }

    private static func isGuide(_ line: String, for section: String) -> Bool {
        line.lowercased().hasPrefix("under \(section.lowercased()),")
    }

    private static func heading(_ line: String) -> String? {
        guard line.hasPrefix("## ") else { return nil }
        let name = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

/// The items that a model wrote under section labels, and their join.
enum MeetingSummaryItems {
    /// Reads "Label: a; b" lines, and a label line ("Label:" or "## Label")
    /// followed by "- " or "1. " lines, or by "a; b" lines. Lines under other
    /// labels, and items that say that there is none, go.
    static func parse(_ answer: String, sections: [String]) -> [String: [String]] {
        var items: [String: [String]] = [:]
        var current: String?
        for raw in answer.components(separatedBy: .newlines) {
            let line = raw.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            if let (section, rest) = labeled(line, sections: sections) {
                current = section
                items[section, default: []] += rest.components(separatedBy: ";").compactMap { clean($0, section: section) }
            } else if line.hasPrefix("#") || line.hasSuffix(":") {
                current = nil
            } else if let current, let item = listItem(line) {
                items[current, default: []] += [clean(item, section: current)].compactMap { $0 }
            } else if let current {
                items[current, default: []] += line.components(separatedBy: ";").compactMap { clean($0, section: current) }
            }
        }
        return items
    }

    /// The items of each section in the order of `answers`, each once: an
    /// item goes when an earlier item of the section has the same words in
    /// the same order.
    static func join(_ answers: [[String: [String]]], sections: [String]) -> [String: [String]] {
        var joined: [String: [String]] = [:]
        for section in sections {
            var seen: Set<[String]> = []
            joined[section] = answers.flatMap { $0[section] ?? [] }.filter { item in
                let words = MeetingTranscript.words(in: item)
                return !words.isEmpty && seen.insert(words).inserted
            }
        }
        return joined
    }

    /// A transcript sentence that the text match finds for `item` asks a
    /// question: with a question mark, or in English with "whether" (not
    /// "whether or not"), "wonder", "the question is", "know if" or "know
    /// whether".
    static func isAsked(_ item: String, by matcher: MeetingLineMatcher) -> Bool {
        matcher.best(forQuestion: item).contains { $0.text.contains(where: questionMarks.contains) || $0.text.contains(indirectQuestion) }
    }

    /// A text match over each sentence of the turns of `segments`: a segment
    /// can hold a question and a remark, and a question can go on into the
    /// next segment.
    static func questionMatcher(_ segments: [MeetingSegment]) -> MeetingLineMatcher {
        let tokenizer = NLTokenizer(unit: .sentence)
        return MeetingLineMatcher(segments: MeetingTranscript.runs(segments).flatMap { segment in
            tokenizer.string = segment.text
            return tokenizer.tokens(for: segment.text.startIndex ..< segment.text.endIndex).map {
                segment.withText(segment.text[$0].trimmingCharacters(in: .whitespacesAndNewlines))
            }
        })
    }

    private static let questionMarks: Set<Character> = ["?", "？", "؟"]
    private static let indirectQuestion = /(?i)\b(whether(?! or not\b)|wonder(s|ed|ing)?|the question is|know (if|whether))\b/

    /// The text of a "- ", "* ", "• ", "1. " or "1) " line.
    private static func listItem(_ line: String) -> String? {
        for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count))
        }
        let digits = line.prefix { $0.isNumber }
        let rest = line.dropFirst(digits.count)
        guard !digits.isEmpty, rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return String(rest.dropFirst(2))
    }

    private static func labeled(_ line: String, sections: [String]) -> (String, String)? {
        let text = line.drop { $0 == "#" || $0 == "-" || $0 == " " }
        for section in sections where text.lowercased().hasPrefix(section.lowercased()) {
            let rest = text.dropFirst(section.count).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty {
                return (section, "")
            }
            if rest.hasPrefix(":") {
                return (section, String(rest.dropFirst()))
            }
        }
        return nil
    }

    private static func clean(_ item: String, section: String) -> String? {
        let text = item.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ";,")))
            .replacing(/^(?:[-*•]\ +)+/, with: "")
        return MeetingSummaryText.saysNothing(text, about: section) ? nil : text
    }
}

/// Turns a model's answer into a title and a clean body.
enum MeetingSummaryText {
    static let maximumTitleLength = 80
    /// A longer first line is a sentence of the summary, not a title.
    static let maximumTitleWords = 12

    /// The first line is the title unless it is a section heading or a
    /// sentence. Lists use "- ", every heading uses "## ", and a section with
    /// nothing in it goes.
    static func parse(_ answer: String) -> (title: String?, body: String) {
        var lines = answer.components(separatedBy: .newlines)
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        var title: String?
        if let first = lines.first,
           !first.trimmingCharacters(in: .whitespaces).hasPrefix("##"),
           let cleaned = cleanTitle(first),
           MeetingTranscript.words(in: cleaned).count <= maximumTitleWords {
            title = cleaned
            lines.removeFirst()
        }
        return (title, sections(lines.map(normalize)))
    }

    /// `body` with each line of the notes in it word for word. A line of the
    /// body with the words of a notes line becomes that line; the notes
    /// lines that no line of the body holds go to the end of the "Notes"
    /// section.
    static func keeping(_ notes: [String], in body: String) -> String {
        guard !notes.isEmpty else { return body }
        var open = notes.map { (line: $0, words: MeetingTranscript.words(in: $0)) }
        var lines = body.components(separatedBy: "\n")
        for index in lines.indices {
            guard let text = MeetingSummarySource.line(lines[index]), lines[index].hasSuffix(text) else { continue }
            let words = MeetingTranscript.words(in: text)
            guard !words.isEmpty, let match = open.firstIndex(where: { $0.words == words }) else { continue }
            lines[index] = String(lines[index].dropLast(text.count)) + open.remove(at: match).line
        }
        guard !open.isEmpty else { return lines.joined(separator: "\n") }
        let added = open.map { "- \($0.line)" }
        let heading = "## \(MeetingSummaryLayout.notesSection)".lowercased()
        if let start = lines.firstIndex(where: { $0.lowercased() == heading }) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.endIndex
            let last = lines[start ..< end].lastIndex { !$0.isEmpty } ?? start
            lines.insert(contentsOf: added, at: last + 1)
            return lines.joined(separator: "\n")
        }
        return lines.joined(separator: "\n") + "\n\n" + (["## \(MeetingSummaryLayout.notesSection)"] + added).joined(separator: "\n")
    }

    /// `body` without the lines under its "Open questions" heading that no
    /// transcript sentence asks (`MeetingSummaryItems.isAsked`), and
    /// without the heading when none stays. A line of `notes` stays.
    static func askedQuestions(in body: String, notes: Set<String>, segments: [MeetingSegment]) -> String {
        let matcher = MeetingSummaryItems.questionMatcher(segments)
        return body.components(separatedBy: "\n\n")
            .compactMap { block in
                var lines = block.components(separatedBy: "\n")
                guard let heading = lines.first, heading.hasPrefix("## "), MeetingSummaryLayout.isOpenQuestions(heading.dropFirst(3).trimmingCharacters(in: .whitespaces)) else { return block }
                lines = [heading] + lines.dropFirst().filter { line in
                    guard let text = MeetingSummarySource.line(line), !notes.contains(text) else { return true }
                    return MeetingSummaryItems.isAsked(text, by: matcher)
                }
                return lines.count > 1 ? lines.joined(separator: "\n") : nil
            }
            .joined(separator: "\n\n")
    }

    /// The title line and the first paragraph of an overview answer: a model
    /// that goes on after the paragraph repeats the notes. `heading` is the
    /// template's name of the paragraph, which the request shows.
    static func overview(_ answer: String, heading: String?) -> (title: String?, paragraph: String) {
        var lines = answer.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces) }
            .drop { $0.isEmpty }
        var title: String?
        if let first = lines.first, first.lowercased().hasPrefix("title:") {
            title = cleanTitle(first)
            lines = lines.dropFirst()
        }
        var body = Array(lines.drop { $0.isEmpty || $0.hasPrefix("#") })
        if let first = body.first {
            body[0] = withoutParagraphLabel(first, heading: heading)
        }
        let paragraph = body
            .drop { $0.isEmpty || $0.hasPrefix("#") }
            .prefix { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("- ") && !$0.hasPrefix("* ") }
            .joined(separator: " ")
        return (title, completeSentences(paragraph))
    }

    /// Apple's model cuts an answer at its output limit with no error, so the
    /// paragraph can end in the middle of a sentence.
    private static func completeSentences(_ text: String) -> String {
        var end: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let mark = text[index]
            // "2.4" has a point inside a sentence; a full-width mark needs no space.
            if ".!?…।".contains(mark), next == text.endIndex || text[next].isWhitespace {
                end = next
            } else if "。！？".contains(mark) {
                end = next
            }
            index = next
        }
        return end.map { String(text[..<$0]) } ?? text
    }

    /// "Overview: The team…" without "Overview:", and a line of only
    /// "Overview" as an empty line. A model told to write no headings can keep
    /// the heading word of the request, so "Overview The team…" also loses it
    /// when Overview is `heading`; "Summary API changes…" keeps its first word.
    private static func withoutParagraphLabel(_ line: String, heading: String?) -> String {
        for label in MeetingSummaryLayout.paragraphNames where line.lowercased().hasPrefix(label) {
            let rest = line.dropFirst(label.count)
            if rest.isEmpty || rest.hasPrefix(":") {
                return rest.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            if label == heading?.lowercased(), rest.first?.isWhitespace == true, rest.drop(while: \.isWhitespace).first?.isUppercase == true {
                return rest.trimmingCharacters(in: .whitespaces)
            }
        }
        return line
    }

    private static func cleanTitle(_ line: String) -> String? {
        var title = line.trimmingCharacters(in: .whitespaces)
        while title.hasPrefix("#") {
            title.removeFirst()
        }
        title = title.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        if title.lowercased().hasPrefix("title:") {
            title = String(title.dropFirst("title:".count))
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’").union(.whitespaces))
        while title.hasSuffix(".") {
            title.removeLast()
        }
        guard !title.isEmpty else { return nil }
        return String(title.prefix(maximumTitleLength))
    }

    private static func normalize(_ line: String) -> String {
        var line = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("#") {
            line = "## " + line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        } else {
            line = line.replacing(/^(?:[-*•]\ +)+/, with: "- ")
        }
        return line
    }

    private static func sections(_ lines: [String]) -> String {
        var blocks: [(heading: String?, lines: [String])] = [(nil, [])]
        for line in lines {
            if line.hasPrefix("## ") {
                blocks.append((line, []))
            } else if !line.isEmpty {
                blocks[blocks.count - 1].lines.append(line)
            }
        }
        return blocks
            .map { block in
                guard let heading = block.heading else { return block }
                let topic = heading.dropFirst(3).trimmingCharacters(in: .whitespaces)
                return (heading, block.lines.filter { !saysNothing(MeetingActionItems.itemText($0) ?? $0, about: topic) })
            }
            .filter { !$0.lines.isEmpty }
            .map { block in ([block.heading].compactMap { $0 } + block.lines).joined(separator: "\n") }
            .joined(separator: "\n\n")
    }

    /// An item that says that its section has nothing, such as "None.", "No
    /// decisions were made." or "You: no specific action items in this
    /// segment.": after the speaker labels and a colon, if any, and after
    /// "There is", "There are", "There was" or "There were", its first word
    /// is one of `emptyLeads`, and each other word is a word of the section's
    /// name or of `emptyWords`, or "meeting" after "this" or "the". "No
    /// decision about the budget yet", "Pricing: no decision yet" and "No
    /// follow-up meeting." say something. So does "No decision was made,
    /// but ...".
    static func saysNothing(_ item: String, about section: String) -> Bool {
        if let colon = item.firstIndex(of: ":"), checkWords(String(item[..<colon])).allSatisfy(speakerWords.contains),
           saysNothing(String(item[item.index(after: colon)...]), about: section) {
            return true
        }
        var words = checkWords(item)
        if words.count > 2, words[0] == "there", ["is", "are", "was", "were"].contains(words[1]) {
            words.removeFirst(2)
        }
        guard let first = words.first else { return true }
        guard emptyLeads.contains(first) else { return false }
        let topic = Set(checkWords(section))
        let rest = Array(words.dropFirst())
        return rest.indices.allSatisfy { index in
            emptyWords.contains(rest[index]) || topic.contains(rest[index])
                || rest[index] == "meeting" && index > 0 && ["this", "the"].contains(rest[index - 1])
        }
    }

    /// `text` has no word but the words that name a part of the request, such
    /// as "Transcript part reference".
    static func namesOnlyTheRequest(_ text: String) -> Bool {
        checkWords(text).allSatisfy(requestWords.contains)
    }

    /// Lowercased words; "n/a" reads as "none", and "follow-up" is one word.
    private static func checkWords(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: #"\bn/a\b"#, with: "none", options: .regularExpression)
            .split { !($0.isLetter || $0.isNumber || $0 == "-") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
            .filter { !$0.isEmpty }
    }

    private static let emptyLeads: Set<String> = ["no", "none", "nothing", "not"]
    private static let requestWords: Set<String> = ["part", "transcript", "segment", "section", "conversation", "reference", "of", "the", "this"]
    /// `emptyLeads`, the words of the built-in section names and the other
    /// words that models use for a section, verbs that report nothing, and
    /// words that add no fact.
    private static let emptyWords = Set(MeetingTemplate.builtIn.compactMap(MeetingSummaryLayout.init).flatMap(\.sections).flatMap(checkWords))
        .union(emptyLeads)
        .union([
            "decision", "task", "tasks", "action", "actions", "item", "date", "number", "question", "step",
            "update", "blocker", "concern", "strength", "answer", "follow-up", "follow-ups",
            "was", "were", "is", "are", "been", "made", "assigned", "mentioned", "discussed", "agreed", "upon",
            "raised", "noted", "given", "identified", "set", "reached", "listed", "found", "said", "decided", "asked",
            "stated", "established", "specified",
            "in", "or", "and", "any", "the", "this", "yet",
            "specific", "further", "other", "formal", "important", "applicable", "explicit",
            "part", "transcript", "agreement", "segment", "section", "explicitly",
            "for", "of", "topic", "topics", "agreements",
        ])

    /// The speaker labels of a call and the words that a model writes for them.
    private static let speakerWords: Set<String> = ["you", "them", "they", "user", "others", "and"]
}

extension MeetingRecord {
    /// Takes a summary's title only while the meeting has the placeholder
    /// title: a name that the user typed, or that an earlier summary gave,
    /// stays.
    mutating func adoptGeneratedTitle(_ generated: String?) {
        guard titleSource == .placeholder, let generated, !generated.isEmpty else { return }
        title = generated
        titleSource = .generated
    }
}
