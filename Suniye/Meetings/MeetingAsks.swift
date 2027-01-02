import Foundation
import Observation
import SuniyeAnalytics

/// The Asks of the meeting pages and of Ask your meetings: the one Ask that
/// the app schedules, the failed Ask of each meeting, the last answer of each
/// meeting, which `answer.json` keeps, and the answer of Ask your meetings,
/// which stays in memory.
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
    /// The meetings whose `answer.json` does not match `answers`: the last
    /// save or removal failed.
    private(set) var unsaved: Set<UUID> = []
    /// The scheduled Ask of Ask your meetings, until its answer or failure
    /// shows. It and `working` are never both set: the app runs one Ask.
    private(set) var libraryWorking: MeetingLibrarySubmission?
    private(set) var libraryAnswer: MeetingLibraryAnswer?
    private(set) var libraryFailure: MeetingLibraryFailure?
    /// The Ask field of each scope.
    private var libraryComposers: [MeetingLibraryScope: MeetingLibraryComposer] = [:]
    /// The question of each meeting's Ask that stopped with no answer and no
    /// failure, until the meeting's field takes it back.
    private(set) var questionsBack: [UUID: String] = [:]
    /// The read of the saved summaries for a question that may ask for open
    /// work or for the items of one kind, until its list shows or its model
    /// Ask starts. What stops `libraryWorking` also stops it.
    private var libraryRead: LibraryRead?
    /// The scopes whose last Ask needs a model that is not ready: their page
    /// shows why, and the question stays in the field.
    private(set) var needsModel: Set<MeetingLibraryScope> = []
    /// The read of a meeting's saved summary for the Ask that `working`
    /// holds, until its answer shows or its model Ask starts.
    private var summaryRead: Task<Void, Never>?

    private struct LibraryRead {
        let id: UUID
        let question: String
        let scope: MeetingLibraryScope
        /// The finished meetings of `source`.
        let meetings: Set<UUID>
        let source: MeetingLibrarySource
        let task: Task<Void, Never>
    }

    @ObservationIgnored private let modelWork: MeetingModelWork
    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let notesDrafts: MeetingNotesDrafts
    @ObservationIgnored private let textSaves: MeetingTextSaves
    @ObservationIgnored private let analytics: Analytics
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let availability: (MeetingSummaryModelChoice) -> MeetingSummaryAvailability
    /// The summary model of each meeting, which answers its questions. Until
    /// the owner sets it, every meeting stays on the Mac.
    @ObservationIgnored var choice: (UUID) -> MeetingSummaryModelChoice = { _ in .automatic }
    /// The summary model setting, which answers Ask your meetings.
    @ObservationIgnored var libraryChoice: () -> MeetingSummaryModelChoice = { .automatic }
    /// The meetings that changed after the Ask of Ask your meetings was
    /// submitted: it stops when it selects lines of one of them.
    @ObservationIgnored private var changedDuringLibraryAsk: Set<UUID> = []
    /// The meetings whose lines the Ask of Ask your meetings sends to the
    /// model, once it has selected them: a change of one stops it.
    @ObservationIgnored private var libraryCandidates: Set<UUID> = []
    /// Runs before Try Again: a hosted model that stopped its requests after
    /// a plan limit can send one again.
    @ObservationIgnored var onAskedAgain: (() async -> Void)?
    /// The number of the last answer write of each meeting: an older write
    /// that ends after it does not change `unsaved`.
    @ObservationIgnored private var answerWrites: [UUID: Int] = [:]
    /// The meetings whose answer this app run knows: read, or changed. A
    /// read of `answer.json` that ends after a change, or after a write that
    /// failed, does not show the older answer.
    @ObservationIgnored private var known: Set<UUID> = []

    init(
        modelWork: MeetingModelWork,
        store: MeetingStore,
        notesDrafts: MeetingNotesDrafts,
        textSaves: MeetingTextSaves,
        analytics: Analytics,
        now: @escaping () -> Date,
        availability: @escaping (MeetingSummaryModelChoice) -> MeetingSummaryAvailability
    ) {
        self.modelWork = modelWork
        self.store = store
        self.notesDrafts = notesDrafts
        self.textSaves = textSaves
        self.analytics = analytics
        self.now = now
        self.availability = availability
        modelWork.onAskFinished = { [weak self] work, result in
            switch work {
            case let .meeting(submission): self?.finished(submission, with: result)
            case let .library(submission): self?.finished(submission, with: result)
            }
        }
        modelWork.onLibrarySelected = { [weak self] submission, read in
            self?.librarySelected(submission, read: read) ?? false
        }
    }

    /// The on-device model that "Ask on this Mac" uses; nil when none is
    /// ready.
    var onThisMacEngine: MeetingSummaryEngine? {
        guard case let .ready(engine) = availability(.automatic), engine.isOnDevice else { return nil }
        return engine
    }

    /// Reads the meeting's saved answer. An answer that read a line after
    /// the recording's cut goes: the stop did not get to delete it. An
    /// answer with no sentence goes too: the model can be wrong that the
    /// meeting does not say.
    func load(_ record: MeetingRecord) async {
        let id = record.id
        guard !known.contains(id) else { return }
        let saved = await store.answer(of: id)
        guard !known.contains(id) else { return }
        if let saved, saved.answer.sentences.isEmpty || record.transcriptEnd.map(saved.readsPast) == true {
            write(nil, for: id)
            return
        }
        known.insert(id)
        answers[id] = saved
    }

    /// Asks about a meeting, from the transcript lines and the notes as its
    /// page shows them. With `cutoff`, the Ask reads only the lines that end
    /// by it. With `summaryAnswer`, the answer that the saved summary gives
    /// comes first: when it gives one, no model runs. The answer replaces
    /// the meeting's last answer. False when no model can answer, or when the
    /// transcript was deleted.
    func ask(
        _ request: MeetingAskRequest,
        about record: MeetingRecord,
        segments: [MeetingSegment],
        notes: String,
        cutoff: Int? = nil,
        summaryAnswer: (() async -> MeetingSummaryAnswer?)? = nil
    ) -> Bool {
        guard record.transcriptDeletedAt == nil, case let .ready(engine) = availability(choice(record.id)) else { return false }
        let submission = MeetingAskSubmission(
            meetingID: record.id,
            request: request,
            segments: segments,
            record: record,
            notes: notes,
            cutoff: cutoff,
            engine: engine
        )
        submit(submission, summaryAnswer: summaryAnswer)
        return true
    }

    /// Try Again after a failed Ask: `ask` sends its request again, over
    /// the meeting as the page shows it now, as a new question does. False
    /// when `ask` is: the failure stays.
    @discardableResult
    func tryAgain(_ id: UUID, ask: (MeetingAskRequest) -> Bool) async -> Bool {
        guard let failure = failures[id] else { return true }
        await onAskedAgain?()
        guard failures[id]?.submission.id == failure.submission.id else { return true }
        return ask(failure.submission.request)
    }

    /// Ask on this Mac after a failed Ask on a hosted model.
    func askOnThisMac(_ id: UUID) {
        guard let failure = failures[id], let engine = onThisMacEngine else { return }
        submit(failure.submission.again(on: engine))
    }

    /// Cancel of the working Ask.
    func cancel() {
        modelWork.cancelAsk()
        stopWorking()
    }

    func libraryDraft(in scope: MeetingLibraryScope) -> String {
        libraryComposers[scope]?.draft ?? ""
    }

    func setLibraryDraft(_ text: String, in scope: MeetingLibraryScope) {
        libraryComposers[scope, default: MeetingLibraryComposer()].edit(text)
    }

    func takeQuestionBack(_ id: UUID) -> String? {
        questionsBack.removeValue(forKey: id)
    }

    // MARK: - Ask your meetings

    /// Asks across `meetings`, the finished meetings of `scope`, once index
    /// write `indexWrite` has ended; on `engine`, else on the model of the
    /// setting. `me`: the user's email addresses. With no meeting, or none
    /// in the time that limits a question with no subject, the page says so
    /// and no model runs; else false when no model can answer.
    func askLibrary(
        _ request: MeetingAskRequest,
        in scope: MeetingLibraryScope,
        meetings: [MeetingRecord],
        me: Set<String>,
        index: MeetingIndex,
        after indexWrite: Int,
        on engine: MeetingSummaryEngine? = nil
    ) -> Bool {
        guard !meetings.isEmpty else {
            answerLibrary(request, in: scope, meetings: [], of: .transcripts, with: .noMeetings)
            return true
        }
        let asked = now()
        let candidates = meetings.map { MeetingLibraryMeeting($0, me: me) }
        if case let .question(question) = request, let time = MeetingQuestionScope.emptyTime(of: question, meetings: candidates, now: asked, calendar: .current) {
            answerNoMeetings(request, in: scope, meetings: Set(meetings.map(\.id)), of: .transcripts, from: time)
            return true
        }
        let chosen: MeetingSummaryEngine
        if let engine {
            chosen = engine
        } else if case let .ready(engine) = availability(libraryChoice()) {
            chosen = engine
        } else {
            return false
        }
        submitLibrary(MeetingLibrarySubmission(
            request: request,
            scope: scope,
            meetings: candidates,
            engine: chosen,
            index: index,
            store: store,
            indexWrite: indexWrite,
            now: asked
        ))
        return true
    }

    /// Starts `read`, the read of the saved summaries of `meetings` for
    /// `question`: the last Ask, answer and failure of `scope` go. `read`
    /// gets the ID that `endLibraryRead` takes.
    func startLibraryRead(_ question: String, in scope: MeetingLibraryScope, meetings: Set<UUID>, of source: MeetingLibrarySource, read: @escaping (UUID) async -> Void) {
        if working != nil || libraryWorking != nil {
            modelWork.cancelAsk()
        }
        replaceLibraryAsk(in: scope)
        let id = UUID()
        libraryRead = LibraryRead(id: id, question: question, scope: scope, meetings: meetings, source: source, task: Task { await read(id) })
    }

    /// The question of the Ask of `scope` that works: a model Ask or the
    /// read of the summaries.
    func workingLibraryRequest(in scope: MeetingLibraryScope) -> MeetingAskRequest? {
        if let libraryWorking, libraryWorking.scope == scope {
            return libraryWorking.request
        }
        if let libraryRead, libraryRead.scope == scope {
            return .question(libraryRead.question)
        }
        return nil
    }

    /// False when a new Ask, a cancel or a change of the meetings of its
    /// scope stopped the read first.
    func endLibraryRead(_ id: UUID) -> Bool {
        guard libraryRead?.id == id else { return false }
        libraryRead = nil
        return true
    }

    /// Shows the open action items that answer `request`: no model runs.
    /// `started`: when the user asked.
    func answerOpenWork(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, meetings: Set<UUID>, with ask: MeetingOpenWorkAsk, started: ContinuousClock.Instant) {
        answerLibrary(request, in: scope, meetings: meetings, of: .transcriptsAndSummaries, with: .openWork(ask))
        analytics.track(.meetingAsked(
            provider: nil,
            kind: MeetingAskKind(request),
            scope: scope.analytics,
            outcome: .openItems,
            reason: nil,
            durationMs: Int((ContinuousClock.now - started) / .milliseconds(1))
        ))
    }

    /// No meeting of `scope` is from `time`: the page says so, and no model
    /// runs.
    func answerNoMeetings(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, meetings: Set<UUID>, of source: MeetingLibrarySource, from time: String) {
        answerLibrary(request, in: scope, meetings: meetings, of: source, with: .noMeetingsFrom(time))
    }

    /// Shows the items of one kind of the saved summaries that answer
    /// `request`: no model runs. `started`: when the user asked.
    func answerSummaryItems(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, meetings: Set<UUID>, with result: MeetingLibraryResult, started: ContinuousClock.Instant) {
        answerLibrary(request, in: scope, meetings: meetings, of: .transcriptsAndSummaries, with: .answer(result.result.answer), read: result.read, coverage: result.coverage)
        analytics.track(.meetingAsked(
            provider: nil,
            kind: MeetingAskKind(request),
            scope: scope.analytics,
            outcome: .summaryItems,
            reason: nil,
            durationMs: Int((ContinuousClock.now - started) / .milliseconds(1))
        ))
    }

    /// The page of `scope` shows why no model can answer. The field takes
    /// `question` back.
    func showNeedsModel(in scope: MeetingLibraryScope, givingBack question: String? = nil) {
        if let question {
            libraryComposers[scope, default: MeetingLibraryComposer()].giveBack(question)
        }
        needsModel.insert(scope)
    }

    /// No model can answer the new Ask of `scope`: a read of the Ask before
    /// it stops, so its answer does not take the place of the page's reason.
    func refuse(in scope: MeetingLibraryScope) {
        if libraryRead?.scope == scope {
            libraryRead?.task.cancel()
            libraryRead = nil
        }
        needsModel.insert(scope)
    }

    func closeNeedsModel(in scope: MeetingLibraryScope) {
        needsModel.remove(scope)
    }

    func modelBecameReady() {
        needsModel = []
    }

    /// Stops any Ask and shows `content`, which no model wrote.
    private func answerLibrary(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, meetings: Set<UUID>, of source: MeetingLibrarySource, with content: MeetingLibraryAnswer.Content, read: Set<UUID> = [], coverage: String? = nil) {
        if working != nil || libraryWorking != nil {
            modelWork.cancelAsk()
        }
        replaceLibraryAsk(in: scope)
        libraryAnswer = MeetingLibraryAnswer(request: request, scope: scope, meetings: meetings, source: source, content: content, read: read, coverage: coverage)
    }

    /// A model can answer Ask your meetings.
    var canAskLibrary: Bool {
        if case .ready = availability(libraryChoice()) {
            return true
        }
        return false
    }

    func closeLibrary() {
        libraryAnswer = nil
        libraryFailure = nil
    }

    /// A meeting was deleted, or its transcript or speaker names changed: an
    /// answer of Ask your meetings that read it goes, and an Ask that reads
    /// it stops.
    func meetingChanged(_ id: UUID) {
        if libraryAnswer?.read.contains(id) == true {
            libraryAnswer = nil
        }
        if libraryRead?.meetings.contains(id) == true {
            AppLogger.shared.log(.info, "meeting library summary read stopped: a meeting that it reads changed")
            cancel()
        }
        guard libraryWorking != nil else { return }
        changedDuringLibraryAsk.insert(id)
        if libraryCandidates.contains(id) {
            AppLogger.shared.log(.info, "meeting library ask stopped: a meeting that it reads changed")
            cancel()
        }
    }

    /// `meetings` gives the finished meetings of a scope and a source now.
    /// The Ask and the answer of a scope whose meetings are no longer those
    /// that the user asked about end, and the question goes back to the
    /// field.
    func libraryMeetingsChanged(_ meetings: (MeetingLibraryScope, MeetingLibrarySource) -> Set<UUID>) {
        if let libraryWorking, meetings(libraryWorking.scope, .transcripts) != Set(libraryWorking.meetings.map(\.id)) {
            AppLogger.shared.log(.info, "meeting library ask stopped: the meetings of its scope changed")
            cancel()
        }
        if let libraryRead, meetings(libraryRead.scope, libraryRead.source) != libraryRead.meetings {
            AppLogger.shared.log(.info, "meeting library summary read stopped: the meetings of its scope changed")
            cancel()
        }
        if let libraryAnswer, meetings(libraryAnswer.scope, libraryAnswer.source) != libraryAnswer.meetings {
            self.libraryAnswer = nil
            if case let .question(question) = libraryAnswer.request {
                libraryComposers[libraryAnswer.scope, default: MeetingLibraryComposer()].giveBack(question)
            }
        }
    }

    /// False, and the Ask stops, when one of the meetings that it selected
    /// changed after it was submitted.
    private func librarySelected(_ submission: MeetingLibrarySubmission, read: Set<UUID>) -> Bool {
        guard libraryWorking?.id == submission.id else { return false }
        guard read.isDisjoint(with: changedDuringLibraryAsk) else {
            AppLogger.shared.log(.info, "meeting library ask stopped: a meeting that it read changed")
            cancel()
            return false
        }
        libraryCandidates = read
        return true
    }

    private func submitLibrary(_ submission: MeetingLibrarySubmission) {
        replaceLibraryAsk(in: submission.scope)
        changedDuringLibraryAsk = []
        libraryCandidates = []
        libraryWorking = submission
        modelWork.submit(.library(submission))
    }

    /// The scope is gone: its Ask stops, and its answer, failure and field
    /// go.
    func endLibrary(in scope: MeetingLibraryScope) {
        needsModel.remove(scope)
        if libraryWorking?.scope == scope {
            modelWork.cancelAsk()
            libraryWorking = nil
        }
        if let libraryRead, libraryRead.scope == scope {
            libraryRead.task.cancel()
            self.libraryRead = nil
        }
        if libraryAnswer?.scope == scope {
            libraryAnswer = nil
        }
        if libraryFailure?.submission.scope == scope {
            libraryFailure = nil
        }
        libraryComposers[scope] = nil
    }

    /// A new library Ask in `scope` stops the Ask that works and ends the
    /// last library answer and failure. The new question takes the place
    /// of the question of the same scope: a working Ask of the scope, or
    /// one that waits for its field.
    private func replaceLibraryAsk(in scope: MeetingLibraryScope) {
        needsModel.remove(scope)
        if libraryWorking?.scope == scope {
            libraryWorking = nil
        }
        if libraryRead?.scope == scope {
            libraryRead?.task.cancel()
            libraryRead = nil
        }
        stopWorking()
        libraryComposers[scope]?.dropReturned()
        libraryAnswer = nil
        libraryFailure = nil
    }

    private func finished(_ submission: MeetingLibrarySubmission, with result: Result<MeetingAskOutput, MeetingAnswerError>) {
        libraryWorking = nil
        let outcome: MeetingAskOutcome
        switch result {
        case let .success(.library(result)):
            let answer = result.result.answer
            libraryAnswer = MeetingLibraryAnswer(
                request: submission.request,
                scope: submission.scope,
                meetings: Set(submission.meetings.map(\.id)),
                content: result.noMeetingsFrom.map(MeetingLibraryAnswer.Content.noMeetingsFrom) ?? .answer(answer),
                read: result.read,
                lines: result.lines,
                coverage: result.coverage
            )
            outcome = result.listsSummaryItems ? .summaryItems : answer.sentences.isEmpty ? .notSaid : .answered
        case .success:
            return
        case let .failure(error):
            libraryFailure = MeetingLibraryFailure(submission: submission, error: error)
            outcome = MeetingAskOutcome(error)
            AppLogger.shared.log(.error, "meeting library ask failed engine=\(submission.engine.rawValue) outcome=\(outcome.rawValue)")
        }
        analytics.track(.meetingAsked(
            provider: outcome == .summaryItems ? nil : submission.engine,
            kind: MeetingAskKind(submission.request),
            scope: submission.scope.analytics,
            outcome: outcome,
            reason: result.failure,
            durationMs: Int((ContinuousClock.now - submission.started) / .milliseconds(1))
        ))
    }

    func closeFailure(_ id: UUID) {
        failures[id] = nil
    }

    func close(_ id: UUID) {
        answers[id] = nil
        write(nil, for: id)
    }

    /// Saves the answer again, or removes `answer.json` again, after a
    /// failure.
    func saveAgain(_ id: UUID) {
        write(answers[id], for: id)
    }

    /// After the meeting's transcript changed on disk: an Ask that read
    /// other text stops. A save of an edit that the Ask already read changes
    /// nothing.
    func transcriptChanged(_ id: UUID, segments: [MeetingSegment]) {
        guard let working, working.meetingID == id, working.readOtherLines(than: segments) else { return }
        cancel()
    }

    /// The stop cut the recording at sample `cut`: the Ask that read a line
    /// after it stops, and its answer or failure goes.
    func recordingCut(_ id: UUID, at cut: Int) {
        if let working, working.meetingID == id, working.readsPast(cut) {
            cancel()
        }
        if failures[id]?.submission.readsPast(cut) == true {
            failures[id] = nil
        }
        if answers[id]?.readsPast(cut) == true {
            close(id)
        }
    }

    /// The meeting has an Ask to show: one that works, its answer, its
    /// failure, or a failed save of its answer.
    func hasAsk(for id: UUID) -> Bool {
        working?.meetingID == id || failures[id] != nil || answers[id] != nil || unsaved.contains(id)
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

    /// Before the meeting's folder goes: its Ask stops.
    func stop(_ id: UUID) {
        if working?.meetingID == id {
            cancel()
        }
    }

    /// The meeting's folder went: its Ask stops, and its answer and failure
    /// go.
    func forget(_ id: UUID) {
        stop(id)
        meetingChanged(id)
        failures[id] = nil
        answers[id] = nil
        questionsBack[id] = nil
        unsaved.remove(id)
        answerWrites[id] = nil
        known.insert(id)
    }

    /// Keep transcripts deletes the meeting's transcript next: its Ask stops,
    /// and its answer goes from memory and from the disk.
    func transcriptDeleted(_ id: UUID) {
        forget(id)
        write(nil, for: id)
    }

    /// The meeting is back from the Trash: its saved answer loads again.
    func unforget(_ id: UUID) {
        known.remove(id)
    }

    /// Works on `submission` as the Ask of the meeting. With
    /// `summaryAnswer`, the scheduled Ask stops and `summaryAnswer` reads the
    /// saved summary: its answer shows, or with none the model gets
    /// `submission`. A read that Cancel or a new Ask stopped changes nothing.
    private func submit(_ submission: MeetingAskSubmission, summaryAnswer: (() async -> MeetingSummaryAnswer?)? = nil) {
        let asking = working != nil || libraryWorking != nil
        clearForAsk(submission.meetingID)
        working = submission
        guard let summaryAnswer else {
            modelWork.submit(.meeting(submission))
            return
        }
        if asking {
            modelWork.cancelAsk()
        }
        summaryRead = Task { [weak self] in
            let found = await summaryAnswer()
            guard let self, self.working?.id == submission.id, !Task.isCancelled else { return }
            self.summaryRead = nil
            guard let found else {
                self.modelWork.submit(.meeting(submission))
                return
            }
            self.save(MeetingSavedAnswer(submission, answer: found.answer, date: self.now(), summaryDigest: found.digest), for: submission.meetingID)
            self.track(submission, outcome: .openItems)
        }
    }

    /// The Ask of the meeting reads the saved summary, not the transcript.
    var readsSummary: Bool {
        summaryRead != nil
    }

    /// A new Ask of the meeting replaces its answer and failure, and the Ask
    /// that works. The question of a replaced Ask of the same meeting does
    /// not come back: the new one takes its place.
    private func clearForAsk(_ id: UUID) {
        stopWorking()
        failures[id] = nil
        answers[id] = nil
        questionsBack[id] = nil
        write(nil, for: id)
    }

    /// The Ask that works stops with no answer and no failure: its question
    /// goes back to its field.
    private func stopWorking() {
        if let working, case let .question(question) = working.request {
            questionsBack[working.meetingID] = question
        }
        if let libraryWorking, case let .question(question) = libraryWorking.request {
            libraryComposers[libraryWorking.scope, default: MeetingLibraryComposer()].giveBack(question)
        }
        if let libraryRead {
            libraryRead.task.cancel()
            libraryComposers[libraryRead.scope, default: MeetingLibraryComposer()].giveBack(libraryRead.question)
        }
        summaryRead?.cancel()
        summaryRead = nil
        working = nil
        libraryWorking = nil
        libraryRead = nil
    }

    private func finished(_ submission: MeetingAskSubmission, with result: Result<MeetingAskOutput, MeetingAnswerError>) {
        let outcome: MeetingAskOutcome
        switch result {
        case .success(.library):
            return
        case let .success(.answer(result)):
            save(MeetingSavedAnswer(submission, answer: result.answer, date: now()), for: submission.meetingID)
            outcome = result.answer.sentences.isEmpty ? .notSaid : .answered
        case let .failure(error):
            working = nil
            failures[submission.meetingID] = MeetingAskFailure(submission: submission, error: error)
            outcome = MeetingAskOutcome(error)
            AppLogger.shared.log(.error, "meeting ask failed engine=\(submission.engine.rawValue) outcome=\(outcome.rawValue)")
        }
        track(submission, outcome: outcome, reason: result.failure)
    }

    /// The answer of the Ask that works shows, and `answer.json` keeps it.
    private func save(_ saved: MeetingSavedAnswer, for id: UUID) {
        working = nil
        answers[id] = saved
        write(saved, for: id)
    }

    /// Sends `meeting_asked`. A list from the summary used no model, so it
    /// has no provider.
    private func track(_ submission: MeetingAskSubmission, outcome: MeetingAskOutcome, reason: MeetingSummaryFailure? = nil) {
        analytics.track(.meetingAsked(
            provider: outcome == .openItems ? nil : submission.engine,
            kind: MeetingAskKind(submission.request),
            scope: .meeting,
            outcome: outcome,
            reason: reason,
            durationMs: Int((ContinuousClock.now - submission.started) / .milliseconds(1))
        ))
    }

    /// Saves `answer.json`, or deletes it for nil. The writes of one meeting
    /// reach the disk in the order they were asked for, and a quit waits for
    /// them.
    private func write(_ answer: MeetingSavedAnswer?, for id: UUID) {
        known.insert(id)
        unsaved.remove(id)
        let number = (answerWrites[id] ?? 0) + 1
        answerWrites[id] = number
        textSaves.save(.answer, of: id) { [weak self, store] in
            do {
                if let answer {
                    try await store.saveAnswer(answer, for: id)
                } else {
                    try await store.deleteAnswer(of: id)
                }
            } catch {
                let error = error as NSError
                AppLogger.shared.log(.error, "meeting answer not saved id=\(id.uuidString) domain=\(error.domain) code=\(error.code)")
                if let self, self.answerWrites[id] == number {
                    self.unsaved.insert(id)
                }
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

/// The Ask field of one library scope: its text, and the question of an
/// Ask of the scope that stopped with no answer and no failure while the
/// field had text. The field takes that question once it is empty.
struct MeetingLibraryComposer {
    private(set) var draft = ""
    private var returned: String?

    mutating func edit(_ text: String) {
        draft = text
        if draft.isEmpty, let returned {
            draft = returned
            self.returned = nil
        }
    }

    /// A new Ask of the scope takes the place of the question.
    mutating func dropReturned() {
        returned = nil
    }

    /// A newer question takes the place of one that the field did not take.
    mutating func giveBack(_ question: String) {
        if draft.isEmpty {
            draft = question
        } else {
            returned = question
        }
    }
}
