import Foundation
import SuniyeAnalytics

/// Runs every meeting request: the summaries of finished meetings, one at a
/// time, and one Ask. A summary never uses the engine of the Ask, which goes
/// first. On-device work runs only while no dictation runs: a dictation
/// stops it, and it starts again once the dictation ends (a summary where it
/// stopped, an Ask from its start). Hosted work uses nothing that a
/// dictation needs, so it goes on.
@MainActor
final class MeetingModelWork {
    private var running: (id: UUID, engine: MeetingSummaryEngine)?

    private let store: MeetingStore
    private let templates: MeetingTemplateStore
    private let availability: (MeetingSummaryModelChoice) -> MeetingSummaryAvailability
    private let makeModel: (MeetingSummaryEngine) -> MeetingSummaryModel?
    private let analytics: Analytics
    /// The summary model for one meeting. Until the owner sets it, every
    /// meeting stays on the Mac.
    var choice: (UUID) -> MeetingSummaryModelChoice = { _ in .automatic }
    /// Gets the record once its summary state is final, and the summary
    /// when one was written.
    var onFinished: ((MeetingRecord, String?) -> Void)?
    /// Gets the result of the scheduled Ask, once, unless the Ask was
    /// replaced or cancelled.
    var onAskFinished: ((MeetingAskWork, Result<MeetingAskOutput, MeetingAnswerError>) -> Void)?
    /// Gets the meetings whose lines an Ask of Ask your meetings will send
    /// to the model; false stops it.
    var onLibrarySelected: ((MeetingLibrarySubmission, Set<UUID>) -> Bool)?
    /// Runs when the on-device model has no more work, so that Magic Format
    /// can load its own prompt into the model's cache again.
    var onModelIdle: (() -> Void)?
    private var queue: [UUID] = []
    private var writers: [UUID: (engine: MeetingSummaryEngine, writer: MeetingSummaryWriter)] = [:]
    private var task: Task<Void, Never>?
    private var ask: MeetingAskWork?
    private var askTask: Task<Void, Never>?
    /// The engine of the Ask task, until the task exits.
    private var askEngine: MeetingSummaryEngine?
    private var held = false
    /// On-device work ran since the last idle callback.
    private var ranOnDevice = false

    init(
        store: MeetingStore,
        templates: MeetingTemplateStore,
        availability: @escaping (MeetingSummaryModelChoice) -> MeetingSummaryAvailability,
        makeModel: @escaping (MeetingSummaryEngine) -> MeetingSummaryModel?,
        analytics: Analytics
    ) {
        self.store = store
        self.templates = templates
        self.availability = availability
        self.makeModel = makeModel
        self.analytics = analytics
    }

    func enqueue(_ id: UUID) {
        if !queue.contains(id) {
            queue.append(id)
        }
        runNext()
    }

    /// Replaces the scheduled Ask. A summary on its engine stops and runs
    /// again after it.
    func submit(_ work: MeetingAskWork) {
        ask = work
        askTask?.cancel()
        if running?.engine == work.engine {
            task?.cancel()
        }
        runNext()
    }

    /// Ends the scheduled Ask; no result of it shows.
    func cancelAsk() {
        ask = nil
        askTask?.cancel()
        runNext()
    }

    /// For a meeting that goes to the Trash: takes it out of the queue,
    /// stops its summary and returns when no summary of it runs. A write that
    /// already started ends first.
    func removeAndWait(_ id: UUID) async {
        queue.removeAll { $0 == id }
        writers[id] = nil
        guard running?.id == id, let summary = task else { return }
        summary.cancel()
        await summary.value
    }

    func hold(_ held: Bool) {
        self.held = held
        if held {
            if running?.engine.isOnDevice == true {
                task?.cancel()
            }
            if askEngine?.isOnDevice == true {
                askTask?.cancel()
            }
        } else {
            runNext()
        }
    }

    /// Stops the summary in progress when `engine` writes it. The meeting
    /// stays in the queue and runs again with the model of its choice. An
    /// Ask on `engine` fails with `failure`.
    func stopUsing(_ engine: MeetingSummaryEngine, failure: MeetingSummaryFailure) {
        if running?.engine == engine {
            task?.cancel()
        }
        if let ask, ask.engine == engine {
            self.ask = nil
            askTask?.cancel()
            onAskFinished?(ask, .failure(.failed(failure)))
            runNext()
        }
    }

    /// Call when a model becomes ready or goes away, or when the choice of a
    /// meeting changes.
    func availabilityChanged() {
        runNext()
    }

    /// Starts the scheduled Ask once the summary on its engine has stopped;
    /// then the first meeting whose model can run now and is not the engine
    /// of the Ask. A meeting that waits for the local model or for the end of
    /// a dictation does not block a hosted one behind it. With nothing left
    /// to run on the Mac, the idle callback runs once.
    private func runNext() {
        startAsk()
        startSummary()
        if ranOnDevice, !held, task == nil, askTask == nil {
            ranOnDevice = false
            onModelIdle?()
        }
    }

    private func startAsk() {
        guard askTask == nil, let ask, !(held && ask.engine.isOnDevice), running?.engine != ask.engine else { return }
        askEngine = ask.engine
        guard let model = makeModel(ask.engine) else {
            askTask = Task { [weak self] in
                self?.finishAsk(ask, with: .failure(.failed(.notReady)))
            }
            return
        }
        ranOnDevice = ranOnDevice || ask.engine.isOnDevice
        askTask = Task { [weak self] in
            let result: Result<MeetingAskOutput, MeetingAnswerError>?
            do {
                result = .success(try await Self.run(ask, on: model) { submission, read in
                    await self?.onLibrarySelected?(submission, read) ?? false
                })
            } catch let error as MeetingAnswerError {
                result = .failure(error)
            } catch {
                result = Task.isCancelled ? nil : .failure(.failed(.modelError))
            }
            self?.finishAsk(ask, with: result)
        }
    }

    private static func run(
        _ work: MeetingAskWork,
        on model: MeetingSummaryModel,
        selected: @escaping @Sendable (MeetingLibrarySubmission, Set<UUID>) async -> Bool
    ) async throws -> MeetingAskOutput {
        switch work {
        case let .meeting(ask):
            switch ask.request {
            case let .question(question):
                return .answer(try await MeetingAnswerWriter(model: model).answer(question, from: ask.input.shown(namesAttendees: ask.engine.isOnDevice)))
            }
        case let .library(submission):
            let writer = MeetingLibraryWriter(model: model, index: submission.index, store: submission.store)
            return .library(try await writer.answer(submission.request, meetings: submission.meetings, indexWrite: submission.indexWrite, now: submission.now, namesAttendees: submission.engine.isOnDevice) { read in
                await selected(submission, read)
            })
        }
    }

    /// Publishes the result unless the Ask was replaced or its task was
    /// cancelled (`result` is nil after a cancel); a cancelled Ask that is
    /// still scheduled runs again.
    private func finishAsk(_ submission: MeetingAskWork, with result: Result<MeetingAskOutput, MeetingAnswerError>?) {
        askTask = nil
        askEngine = nil
        if let result, !Task.isCancelled, ask?.id == submission.id {
            ask = nil
            onAskFinished?(submission, result)
        }
        runNext()
    }

    private func startSummary() {
        guard task == nil else { return }
        for id in queue {
            guard case let .ready(engine) = availability(choice(id)),
                  !(held && engine.isOnDevice),
                  engine != ask?.engine, engine != askEngine,
                  let writer = writer(for: id, engine: engine) else { continue }
            running = (id, engine)
            ranOnDevice = ranOnDevice || engine.isOnDevice
            task = Task { [weak self] in
                await self?.summarize(id, with: writer, engine: engine)
            }
            return
        }
    }

    private func summarize(_ id: UUID, with writer: MeetingSummaryWriter, engine: MeetingSummaryEngine) async {
        defer {
            running = nil
            task = nil
            runNext()
        }
        guard let record = await store.record(id) else {
            queue.removeAll { $0 == id }
            return
        }
        let started = ContinuousClock.now
        let change: (inout MeetingRecord) -> Void
        let outcome: MeetingOutcome
        var failure: MeetingSummaryFailure?
        var parts: Int?
        var written: String?
        do {
            let segments = try await store.savedSegments(of: id)
            let notes: String
            do {
                notes = try await store.savedNotes(of: id)
            } catch {
                throw MeetingSummaryError.failed(.notesUnreadable)
            }
            let input = MeetingSummaryInput(
                segments: segments,
                notes: notes,
                template: await templates.template(for: record),
                speakerLabels: record.speakerLabels
            )
            let previous: String?
            do {
                previous = try await store.savedSummary(of: id)
            } catch {
                throw PreviousSummaryUnreadable(error: error)
            }
            let summary = try await writer.write(input)
            let body = MeetingActionItems.marked(summary.body, keepingChecksOf: previous)
            let source = MeetingSummarySource(body: body, input: input, transcript: MeetingTranscript.final(segments, of: record))
            try await store.saveSummarySource(source, for: id)
            try await store.saveSummary(body, for: id)
            change = {
                $0.adoptGeneratedTitle(summary.title)
                $0.status = .done
                $0.summaryFailure = nil
                $0.summaryEditedAt = nil
            }
            outcome = .done
            parts = summary.parts
            written = body
        } catch is CancellationError {
            return
        } catch MeetingSummaryError.tooLittleSpeech {
            change = { $0.status = .noSpeech }
            outcome = .noSpeech
        } catch let unreadable as PreviousSummaryUnreadable {
            // Its checks would go: the summary stays as it is.
            AppLogger.shared.log(.error, "meeting summary not written again, the summary cannot be read id=\(id.uuidString) error=\(unreadable.error.localizedDescription)")
            change = {
                $0.status = .summaryFailed
                $0.summaryFailure = nil
            }
            outcome = .failed
        } catch {
            // Only the kind: app.log goes into diagnostic reports.
            let kind: MeetingSummaryFailure
            switch error {
            case let MeetingSummaryError.failed(failed):
                kind = failed
            case MeetingStore.StoreError.unreadableTranscript:
                kind = .transcriptUnreadable
            default:
                kind = .modelError
            }
            AppLogger.shared.log(.error, "meeting summary failed id=\(id.uuidString) engine=\(engine.rawValue) failure=\(kind.rawValue)")
            change = {
                $0.status = .summaryFailed
                $0.summaryFailure = kind
            }
            outcome = .failed
            failure = kind
        }
        // Only a stopped run keeps its answers: the next run of a finished
        // one must ask the model again.
        writers[id] = nil
        analytics.track(.meetingSummarized(
            provider: engine,
            outcome: outcome,
            reason: failure,
            parts: parts,
            durationMs: Int((ContinuousClock.now - started) / .milliseconds(1))
        ))
        queue.removeAll { $0 == id }
        do {
            onFinished?(try await store.update(id) {
                change(&$0)
                $0.summaryEngine = engine
                $0.summaryOnThisMac = false
            }, written)
        } catch {
            AppLogger.shared.log(.error, "meeting summary state not saved id=\(id.uuidString) error=\(error.localizedDescription)")
        }
    }

    /// One writer per meeting and model until its summary ends, so a stopped
    /// summary reuses the answers that it already has.
    private func writer(for id: UUID, engine: MeetingSummaryEngine) -> MeetingSummaryWriter? {
        if let existing = writers[id], existing.engine == engine {
            return existing.writer
        }
        guard let model = makeModel(engine) else { return nil }
        let writer = MeetingSummaryWriter(model: model)
        writers[id] = (engine, writer)
        return writer
    }
}

/// The summary before cannot be read, so a new one would lose its checks.
private struct PreviousSummaryUnreadable: Error {
    let error: Error
}
