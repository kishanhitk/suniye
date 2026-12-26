import Foundation

/// A part of a meeting that the user edits on its page.
enum MeetingTextPart: Hashable, CaseIterable {
    case title
    case notes
    case summary
    case transcript
    /// The last answer of an Ask, which the app writes, not the user.
    case answer
}

enum MeetingEditError: LocalizedError {
    case summaryNotSaved

    var errorDescription: String? {
        switch self {
        case .summaryNotSaved: "Suniye can’t write the summary file."
        }
    }
}

/// The saves of the text that the user edits on a meeting page. A burst of
/// typing writes once, after a short pause; a page change writes at once; a
/// quit waits for every save. The saves of one part run in the order they
/// were asked for, so an older text never lands after a newer one.
@MainActor
final class MeetingTextSaves {
    private struct Key: Hashable {
        let meetingID: UUID
        let part: MeetingTextPart
    }

    private struct Waiting {
        let save: () async throws -> Void
        let timer: Task<Void, Never>
    }

    /// The last save of a part failed, and no later save of it worked.
    private struct Failure {
        let save: () async throws -> Void
        let error: Error
    }

    private struct Running {
        let token: UUID
        let task: Task<Void, Never>
    }

    private let pause = Duration.milliseconds(750)
    private var waiting: [Key: Waiting] = [:]
    private var running: [Key: Running] = [:]
    private var failures: [Key: Failure] = [:]

    /// Nothing waits and nothing runs.
    var isIdle: Bool {
        waiting.isEmpty && running.isEmpty
    }

    /// The last save of a part failed, and no later save of it worked.
    var hasFailures: Bool {
        !failures.isEmpty
    }

    /// A save of this part of the meeting waits or runs.
    func hasWork(_ part: MeetingTextPart, of meetingID: UUID) -> Bool {
        let key = Key(meetingID: meetingID, part: part)
        return waiting[key] != nil || running[key] != nil
    }

    /// Keeps the newest text of a part. It saves after the pause, unless more
    /// typing comes first.
    func stage(_ part: MeetingTextPart, of meetingID: UUID, save: @escaping () async throws -> Void) {
        let key = Key(meetingID: meetingID, part: part)
        waiting[key]?.timer.cancel()
        let pause = pause
        let timer = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            self?.start(key)
        }
        waiting[key] = Waiting(save: save, timer: timer)
    }

    /// Saves a part now, with no pause: an edit that ended, such as a title
    /// after Return.
    func save(_ part: MeetingTextPart, of meetingID: UUID, save: @escaping () async throws -> Void) {
        stage(part, of: meetingID, save: save)
        start(Key(meetingID: meetingID, part: part))
    }

    /// Stages the text of an edit that goes on; saves the text of an edit
    /// that ended now.
    func edited(_ part: MeetingTextPart, of meetingID: UUID, ended: Bool, save: @escaping () async throws -> Void) {
        if ended {
            self.save(part, of: meetingID, save: save)
        } else {
            stage(part, of: meetingID, save: save)
        }
    }

    /// Starts the waiting saves of one meeting: its page goes away or shows
    /// another tab.
    func saveNow(_ meetingID: UUID) {
        for key in waiting.keys where key.meetingID == meetingID {
            start(key)
        }
    }

    /// Returns when no save of one meeting waits or runs, also one that the
    /// user typed while a save ran: Regenerate and Transcribe Again read what
    /// the user typed.
    func finish(_ meetingID: UUID) async {
        while true {
            saveNow(meetingID)
            guard let next = running.first(where: { $0.key.meetingID == meetingID })?.value else { return }
            await next.task.value
        }
    }

    /// `finish`, and then each part of the meeting whose last save failed
    /// saves again. Returns the first part that is still not saved, with its
    /// error.
    func finishAll(_ meetingID: UUID) async -> (part: MeetingTextPart, error: Error)? {
        await finish(meetingID)
        for part in MeetingTextPart.allCases {
            if let failed = failures[Key(meetingID: meetingID, part: part)] {
                save(part, of: meetingID, save: failed.save)
            }
        }
        await finish(meetingID)
        for part in MeetingTextPart.allCases {
            if let failed = failures[Key(meetingID: meetingID, part: part)] {
                return (part, failed.error)
            }
        }
        return nil
    }

    /// The error of the last save of the part, while no later save of it
    /// worked.
    func failure(_ part: MeetingTextPart, of meetingID: UUID) -> Error? {
        failures[Key(meetingID: meetingID, part: part)]?.error
    }

    /// A failed save of the part, if any, saves `save` when it is retried.
    func retryFailure(_ part: MeetingTextPart, of meetingID: UUID, with save: @escaping () async throws -> Void) {
        let key = Key(meetingID: meetingID, part: part)
        if let failed = failures[key] {
            failures[key] = Failure(save: save, error: failed.error)
        }
    }

    /// Saves each part whose last save failed again. Call it when no save
    /// waits or runs, so no older text lands after a newer save.
    func retryFailures() {
        for (key, failed) in failures {
            save(key.part, of: key.meetingID, save: failed.save)
        }
    }

    /// The meeting is deleted: its failed saves are not retried, except the
    /// failed save of `kept`.
    func forget(_ meetingID: UUID, except kept: MeetingTextPart? = nil) {
        failures = failures.filter { $0.key.meetingID != meetingID || $0.key.part == kept }
    }

    /// Returns when no save waits or runs: a quit.
    func finish() async {
        while true {
            for key in waiting.keys {
                start(key)
            }
            guard let next = running.values.first else { return }
            await next.task.value
        }
    }

    private func start(_ key: Key) {
        guard let entry = waiting.removeValue(forKey: key) else { return }
        entry.timer.cancel()
        let previous = running[key]?.task
        let token = UUID()
        let task = Task { [weak self] in
            await previous?.value
            do {
                try await entry.save()
                self?.failures[key] = nil
            } catch {
                self?.failures[key] = Failure(save: entry.save, error: error)
            }
            if self?.running[key]?.token == token {
                self?.running[key] = nil
            }
        }
        running[key] = Running(token: token, task: task)
    }
}
