import Foundation
import Observation
import SuniyeAnalytics

/// The Asks of the meeting pages: the one Ask that the app schedules, the
/// failed Ask of each meeting, and the last answer of each meeting, which
/// `answer.json` keeps.
@MainActor
@Observable
final class MeetingAsks {
    /// The scheduled Ask, until its answer or failure shows.
    private(set) var working: MeetingAskSubmission?
    /// The last failed Ask of each meeting, until the user closes it or asks
    /// about the meeting again.
    private(set) var failures: [UUID: MeetingAskFailure] = [:]
    /// The last answer of each meeting whose page read it.
    private(set) var answers: [UUID: MeetingSavedAnswer] = [:]
    /// The "Shorter summary" of each meeting, until Close, a replace, a
    /// regenerate or a quit.
    private(set) var proposals: [UUID: MeetingProposalState] = [:]
    private(set) var recipes = MeetingRecipe.builtIn

    @ObservationIgnored private let modelWork: MeetingModelWork
    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let recipeStore: MeetingRecipeStore
    @ObservationIgnored private let notesDrafts: MeetingNotesDrafts
    @ObservationIgnored private let textSaves: MeetingTextSaves
    @ObservationIgnored private let analytics: Analytics
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let availability: (MeetingSummaryModelChoice) -> MeetingSummaryAvailability
    /// The summary model of each meeting, which answers its questions. Until
    /// the owner sets it, every meeting stays on the Mac.
    @ObservationIgnored var choice: (UUID) -> MeetingSummaryModelChoice = { _ in .automatic }
    /// Runs before Try Again: a hosted model that stopped its requests after
    /// a plan limit can send one again.
    @ObservationIgnored var onAskedAgain: (() async -> Void)?
    /// The meetings whose answer this app run knows: read, or changed. A
    /// read of `answer.json` that ends after a change, or after a write that
    /// failed, does not show the older answer.
    @ObservationIgnored private var known: Set<UUID> = []

    init(
        modelWork: MeetingModelWork,
        store: MeetingStore,
        recipeStore: MeetingRecipeStore,
        notesDrafts: MeetingNotesDrafts,
        textSaves: MeetingTextSaves,
        analytics: Analytics,
        now: @escaping () -> Date,
        availability: @escaping (MeetingSummaryModelChoice) -> MeetingSummaryAvailability
    ) {
        self.modelWork = modelWork
        self.store = store
        self.recipeStore = recipeStore
        self.notesDrafts = notesDrafts
        self.textSaves = textSaves
        self.analytics = analytics
        self.now = now
        self.availability = availability
        modelWork.onAskFinished = { [weak self] submission, result in self?.finished(submission, with: result) }
    }

    func loadRecipes() async {
        recipes = await recipeStore.recipes()
    }

    /// Saves the list of the recipe editor. Names are trimmed; an empty one
    /// stops the save.
    func saveRecipes(_ drafts: [MeetingRecipe]) async throws {
        let drafts = drafts.map { recipe in
            var recipe = recipe
            recipe.name = recipe.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return recipe
        }
        if let unnamed = drafts.first(where: { $0.name.isEmpty }) {
            throw MeetingRecipeError.emptyName(recipeID: unnamed.id)
        }
        try await recipeStore.save(drafts)
        recipes = drafts
    }

    /// The on-device model that "Ask on this Mac" uses; nil when none is
    /// ready.
    var onThisMacEngine: MeetingSummaryEngine? {
        guard case let .ready(engine) = availability(.automatic), engine.isOnDevice else { return nil }
        return engine
    }

    /// Reads the meeting's last answer for its page.
    func load(_ id: UUID) async {
        guard !known.contains(id) else { return }
        let saved = await store.answer(of: id)
        guard !known.contains(id) else { return }
        known.insert(id)
        answers[id] = saved
    }

    /// Asks about a finished meeting, from the transcript lines and the notes
    /// as its page shows them, and for "Shorter summary" its summary body.
    /// The answer replaces the meeting's last answer. False when no model can
    /// answer.
    func ask(_ request: MeetingAskRequest, about record: MeetingRecord, segments: [MeetingSegment], notes: String, summary: String? = nil) -> Bool {
        guard case let .ready(engine) = availability(choice(record.id)) else { return false }
        if request.rewritesSummary, summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            return false
        }
        submit(MeetingAskSubmission(
            meetingID: record.id,
            request: request,
            segments: segments,
            record: record,
            notes: notes,
            summary: request.rewritesSummary ? summary : nil,
            engine: engine
        ))
        return true
    }

    /// Try Again after a failed Ask: the same request and input, on the
    /// same engine.
    func tryAgain(_ id: UUID) async {
        guard let failure = failures[id] else { return }
        await onAskedAgain?()
        guard failures[id]?.submission.id == failure.submission.id else { return }
        submit(failure.submission.again())
    }

    /// Ask on this Mac after a failed Ask on a hosted model.
    func askOnThisMac(_ id: UUID) {
        guard let failure = failures[id], let engine = onThisMacEngine else { return }
        submit(failure.submission.again(on: engine))
    }

    /// Cancel of the working Ask.
    func cancel() {
        modelWork.cancelAsk()
        working = nil
    }

    func closeFailure(_ id: UUID) {
        failures[id] = nil
    }

    func closeProposal(_ id: UUID) {
        proposals[id] = nil
    }

    /// The submission of the meeting's proposal that shows its text.
    func readyProposal(_ id: UUID) -> UUID? {
        guard case let .ready(proposal) = proposals[id] else { return nil }
        return proposal.submission.id
    }

    /// The summary or the notes changed after the proposal: its text goes,
    /// and the page offers Ask Again.
    func proposalChanged(_ id: UUID) {
        guard case let .ready(proposal) = proposals[id] else { return }
        proposals[id] = .changed(proposal.submission.request)
    }

    /// Before a regenerate or another new summary of the meeting: its
    /// proposal goes, and a "Shorter summary" that runs or failed stops.
    func summaryWillChange(_ id: UUID) {
        proposals[id] = nil
        if failures[id]?.submission.request.rewritesSummary == true {
            failures[id] = nil
        }
        if let working, working.meetingID == id, working.request.rewritesSummary {
            cancel()
        }
    }

    func close(_ id: UUID) {
        answers[id] = nil
        write(nil, for: id)
    }

    /// After the meeting's transcript changed on disk: an Ask that read
    /// other text stops. A save of an edit that the Ask already read changes
    /// nothing.
    func transcriptChanged(_ id: UUID, segments: [MeetingSegment]) {
        guard let working, working.meetingID == id, working.transcriptDigest != MeetingTextDigest.transcript(segments) else { return }
        cancel()
    }

    /// Appends the question and the answer to the notes. The answer stays
    /// up to date with the notes when it was before.
    func addToNotes(_ id: UUID) async throws {
        guard let saved = answers[id] else { return }
        let (before, after) = try await notesDrafts.append(saved.request.title + "\n\n" + saved.answer.plainText, to: id)
        let updated = saved.addedToNotes(before: before, after: after)
        guard updated != saved, answers[id] == saved else { return }
        answers[id] = updated
        write(updated, for: id)
    }

    /// For a deleted meeting: its Ask stops, and its answer goes with its
    /// folder.
    func forget(_ id: UUID) {
        if working?.meetingID == id {
            cancel()
        }
        failures[id] = nil
        answers[id] = nil
        proposals[id] = nil
        known.insert(id)
    }

    private func submit(_ submission: MeetingAskSubmission) {
        failures[submission.meetingID] = nil
        proposals[submission.meetingID] = nil
        answers[submission.meetingID] = nil
        write(nil, for: submission.meetingID)
        working = submission
        modelWork.submit(submission)
    }

    private func finished(_ submission: MeetingAskSubmission, with result: Result<MeetingAskOutput, MeetingAnswerError>) {
        let outcome: MeetingAskOutcome
        switch result {
        case let .success(.answer(result)):
            let saved = MeetingSavedAnswer(submission, answer: result.answer, date: now())
            working = nil
            answers[submission.meetingID] = saved
            write(saved, for: submission.meetingID)
            outcome = saved.answer.sentences.isEmpty ? .notSaid : .answered
        case let .success(.proposal(body)):
            working = nil
            proposals[submission.meetingID] = .ready(MeetingSummaryProposal(submission: submission, body: body))
            outcome = .answered
        case let .failure(error):
            working = nil
            failures[submission.meetingID] = MeetingAskFailure(submission: submission, error: error)
            outcome = MeetingAskOutcome(error)
            AppLogger.shared.log(.error, "meeting ask failed engine=\(submission.engine.rawValue) outcome=\(outcome.rawValue)")
        }
        analytics.track(.meetingAsked(
            provider: submission.engine,
            kind: MeetingAskKind(submission.request),
            scope: .meeting,
            outcome: outcome,
            reason: result.failure,
            durationMs: Int((ContinuousClock.now - submission.started) / .milliseconds(1))
        ))
    }

    /// Saves `answer.json`, or deletes it for nil. The writes of one meeting
    /// reach the disk in the order they were asked for, and a quit waits for
    /// them.
    private func write(_ answer: MeetingSavedAnswer?, for id: UUID) {
        known.insert(id)
        textSaves.save(.answer, of: id) { [store] in
            do {
                if let answer {
                    try await store.saveAnswer(answer, for: id)
                } else {
                    try await store.deleteAnswer(of: id)
                }
            } catch {
                let error = error as NSError
                AppLogger.shared.log(.error, "meeting answer not saved id=\(id.uuidString) domain=\(error.domain) code=\(error.code)")
            }
        }
    }
}

private extension Result<MeetingAskOutput, MeetingAnswerError> {
    var failure: MeetingSummaryFailure? {
        guard case let .failure(.failed(failure)) = self else { return nil }
        return failure
    }
}
